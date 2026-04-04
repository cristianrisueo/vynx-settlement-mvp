# VynX Settlement — Interaction Flows

## 1. Happy Path: Lock → Relayer Signs → Solver Claims

This is the primary settlement path. An Agent locks USDC, the Relayer authorises the correct
solver off-chain, and the solver (or any caller possessing the signature) submits the claim
on-chain.

```mermaid
sequenceDiagram
    participant A as Agent (AgentKit)
    participant VS as VynxSettlement
    participant USDC as USDC ERC-20
    participant R as Relayer (Go)
    participant S as Solver

    A->>VS: lockIntent(intentId, USDC, amount)
    VS->>USDC: safeTransferFrom(agent, contract, amount)
    USDC-->>VS: transfer confirmed
    VS-->>A: emit IntentLocked(intentId, agent, USDC, amount)

    Note over R: Off-chain: Relayer validates the fill and<br/>signs keccak256(intentId || solver)<br/>with the Ethereum signed-message prefix.

    R-->>S: delivers relayerSignature (65 bytes, r||s||v)

    S->>VS: claimFunds(intentId, solver, relayerSignature)
    Note over VS: 1. Load escrow (single SLOAD)<br/>2. Assert agent != address(0)<br/>3. Assert !isResolved<br/>4. Recover signer via ECDSA<br/>5. Assert recoveredSigner == relayerSigner<br/>6. Set isResolved = true (CEI)<br/>7. safeTransfer to solver
    VS->>USDC: safeTransfer(solver, amount)
    USDC-->>S: transfer confirmed
    VS-->>S: emit FundsClaimed(intentId, solver, USDC, amount)
```

---

## 2. Refund Path: Lock → 24-Hour Timeout → Agent Reclaims

If the Relayer does not settle the intent within 24 hours (e.g. due to a fill failure or
service disruption), the Agent can unconditionally reclaim their tokens.

```mermaid
sequenceDiagram
    participant A as Agent (AgentKit)
    participant VS as VynxSettlement
    participant USDC as USDC ERC-20

    A->>VS: lockIntent(intentId, USDC, amount)
    VS->>USDC: safeTransferFrom(agent, contract, amount)
    USDC-->>VS: transfer confirmed
    VS-->>A: emit IntentLocked(intentId, agent, USDC, amount)

    Note over VS: block.timestamp < lockedAt + 24h<br/>refundIntent() reverts with RefundNotReadyYet

    Note over A,VS: 24 hours elapse with no claimFunds call.

    A->>VS: refundIntent(intentId)
    Note over VS: 1. Load escrow (single SLOAD)<br/>2. Assert agent != address(0)<br/>3. Assert !isResolved<br/>4. Assert block.timestamp >= lockedAt + REFUND_TIMEOUT<br/>5. Set isResolved = true (CEI)<br/>6. safeTransfer to agent
    VS->>USDC: safeTransfer(agent, amount)
    USDC-->>A: transfer confirmed
    VS-->>A: emit IntentRefunded(intentId, agent, USDC, amount)
```

---

## 3. Multi-Intent Scenario: Concurrent Lock → Claim One, Refund the Other

Two intents are locked simultaneously. The first is settled by the Relayer and claimed by
a solver. The second times out and is refunded to the Agent. The contract's USDC balance
reaches zero only after both resolutions complete.

```mermaid
sequenceDiagram
    participant A as Agent
    participant VS as VynxSettlement
    participant USDC as USDC ERC-20
    participant S as Solver

    A->>VS: lockIntent(intentA, USDC, amount)
    VS->>USDC: safeTransferFrom(agent, contract, amount)
    A->>VS: lockIntent(intentB, USDC, amount)
    VS->>USDC: safeTransferFrom(agent, contract, amount)
    Note over VS: contract holds 2×amount USDC

    S->>VS: claimFunds(intentA, solver, sigA)
    VS->>USDC: safeTransfer(solver, amount)
    Note over VS: contract holds 1×amount USDC

    Note over A,VS: 24 hours elapse with no claim for intentB.

    A->>VS: refundIntent(intentB)
    VS->>USDC: safeTransfer(agent, amount)
    Note over VS: contract holds 0 USDC — fully drained
```

---

## 4. ECDSA Signature Scheme

### 4.1. Message Construction

The Relayer signs a deterministic payload that binds the escrow identity to the authorised
recipient. No nonce is included because `isResolved` provides single-use enforcement on-chain.

```
raw_payload       = abi.encodePacked(intentId, solver)
                  = bytes32(intentId) || bytes20(solver)   [52 bytes total]

message_hash      = keccak256(raw_payload)                 [32 bytes]

eth_signed_hash   = keccak256(
                      "\x19Ethereum Signed Message:\n32"
                      || message_hash
                    )                                       [32 bytes]
```

`MessageHashUtils.toEthSignedMessageHash(message_hash)` implements the `eth_signed_hash`
computation exactly as shown above.

### 4.2. Signing (off-chain, Relayer)

```
(v, r, s) = secp256k1.sign(eth_signed_hash, relayer_private_key)
signature = r || s || v   [65 bytes]
```

### 4.3. Verification (on-chain, `claimFunds`)

```solidity
bytes32 messageHash        = keccak256(abi.encodePacked(intentId, solver));
bytes32 ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash);
address recoveredSigner    = ECDSA.recover(ethSignedMessageHash, relayerSignature);
if (recoveredSigner != relayerSigner) revert InvalidSignature();
```

### 4.4. Replay Protection

A signature for `(intentId, solver)` cannot be replayed for the following reasons:

- Once `claimFunds` succeeds, `isResolved` is set to `true`. Any subsequent call with the
  same `intentId` reverts with `EscrowAlreadyResolved`.
- A signature produced for `intentId A` cannot unlock `intentId B` because `intentId` is
  part of the signed payload.
- A signature authorising `solver X` cannot redirect funds to `solver Y` because `solver`
  is also bound in the payload.

### 4.5. Front-Running Resistance

Because `solver` is included in the signed payload, an adversary who observes a pending
`claimFunds` transaction in the mempool cannot substitute their own address and submit a
competing transaction — the signature would fail ECDSA recovery for any solver address
other than the one the Relayer signed.
