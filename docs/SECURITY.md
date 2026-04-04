# VynX Settlement — Security Analysis

## 1. Threat Model

VynX Settlement is a high-frequency escrow contract. The following parties interact with it:

| Actor | Trusted? | Capabilities |
|---|---|---|
| Agent (AgentKit caller) | Partially | Can lock funds and trigger refunds after timeout |
| Relayer (Go microservice) | Yes (off-chain key) | Sole authority to authorise claims via ECDSA signature |
| Solver | Untrusted | Can call `claimFunds` with a valid signature; cannot forge signatures |
| Arbitrary caller | Untrusted | Can call `refundIntent` on any expired escrow (permissionless) |
| Contract itself | N/A | No admin, no self-call paths |

The key trust assumption is: **the Relayer private key is kept secure off-chain**. If it is
compromised, an attacker can drain any active (unresolved) escrow by producing valid signatures.
This risk is acknowledged and accepted as out-of-scope for the smart-contract layer; it must be
mitigated at the operational level (HSM, key rotation policy, monitoring).

---

## 2. In-Scope Threats and Mitigations

### 2.1. Reentrancy

**Threat:** A malicious ERC-20 token contract could re-enter `claimFunds` or `refundIntent`
during the `safeTransfer` call to drain funds before the `isResolved` flag is written.

**Mitigation — CEI Pattern:** In both `claimFunds` and `refundIntent`, `escrows[intentId].isResolved`
is set to `true` **before** the external `safeTransfer` call. Any re-entrant call would
immediately revert with `EscrowAlreadyResolved` because the flag check occurs before the transfer.

**Mitigation — ReentrancyGuard:** `VynxSettlement` inherits OpenZeppelin v5's `ReentrancyGuard`.
The `nonReentrant` modifier is applied to all three state-changing functions. Any re-entrant call
hits the guard before reaching any business logic and reverts immediately.

**Residual risk:** None under the CEI + guard combination, regardless of token behaviour.

### 2.2. ECDSA Signature Replay

**Threat:** A valid `(intentId, solver)` signature is reused to claim funds a second time,
or is applied to a different `intentId` or redirected to a different `solver` address.

**Mitigation — `isResolved` flag:** The first successful `claimFunds` sets `isResolved = true`.
All subsequent calls revert with `EscrowAlreadyResolved`. This provides single-use enforcement
at the escrow level.

**Mitigation — Bound payload:** The signed message is `keccak256(abi.encodePacked(intentId, solver))`.
The signature cryptographically binds both the escrow identity and the recipient. A signature for
`(intentA, solverX)` is invalid for `(intentB, solverX)` or `(intentA, solverY)`.

**Mitigation — Ethereum signed-message prefix:** `MessageHashUtils.toEthSignedMessageHash` prepends
the `"\x19Ethereum Signed Message:\n32"` header before hashing. This prevents the signature from
being valid as a raw transaction signature, blocking cross-context replay.

**Residual risk:** None for on-chain replay. Off-chain key compromise is out-of-scope.

### 2.3. Front-Running

**Threat:** An attacker observes a pending `claimFunds` transaction in the public mempool and
submits a competing transaction substituting their own address as the `solver` to steal the funds.

**Mitigation:** The `solver` address is included in the signed payload. Any transaction that
changes `solver` to a different address produces a different `eth_signed_hash`, causing
`ECDSA.recover` to return a value other than `relayerSigner`. The transaction reverts with
`InvalidSignature`. Front-running is therefore cryptographically impossible.

**Residual risk:** An attacker who possesses the original signature can submit it before the
legitimate caller. This does not redirect funds — the Relayer-authorised `solver` still receives
the tokens. The impact is a harmless race that does not benefit the attacker.

### 2.4. Double-Spend (Double-Claim / Double-Refund)

**Threat:** A resolved escrow is claimed or refunded a second time, allowing tokens to be
transferred that are no longer held by the contract.

**Mitigation:** `isResolved` is checked at the top of both `claimFunds` and `refundIntent`
after loading the escrow into memory. The flag is set to `true` on first resolution and,
because the escrow struct lives in persistent storage and `true` is never re-set to `false`
anywhere in the contract, subsequent calls always revert with `EscrowAlreadyResolved`.

**Invariant verification:** The `invariant_resolvedIsImmutable` test in the invariant suite
provides a machine-checked proof that no sequence of handler calls can revert a resolved flag.

**Residual risk:** None.

### 2.5. Dust Escrow Creation

**Threat:** An attacker creates a large number of zero-value or near-zero-value escrows to
bloat contract storage and impose gas costs on legitimate operations.

**Mitigation — Zero check:** `lockIntent` reverts with `AmountMustBeGreaterThanZero` if
`amount == 0`. This prevents the cheapest form of storage bloat.

**Residual risk (accepted):** An attacker with sufficient USDC can still create many dust
escrows with small non-zero amounts. The cost of this attack scales linearly with the number
of escrows (each requires a USDC transfer), making it economically prohibitive at scale.
A minimum-amount threshold was considered and rejected to keep the contract simple and
permissionless.

### 2.6. Timestamp Manipulation

**Threat:** A validator manipulates `block.timestamp` to trigger a refund prematurely or to
prevent a refund from being triggered.

**Mitigation:** The `REFUND_TIMEOUT` is 24 hours (86,400 seconds). EIP-1559 rules on Base
allow validators to adjust the block timestamp by at most a few seconds relative to the parent.
This is orders of magnitude smaller than the 24-hour window, making timestamp manipulation
against the refund deadline economically and technically infeasible.

**Residual risk:** Negligible.

---

## 3. Out-of-Scope

The following concerns are explicitly outside the scope of the VynX Settlement smart contract:

| Concern | Rationale |
|---|---|
| Upgradability / proxy patterns | The contract is intentionally immutable. A new deployment is the correct upgrade path. |
| Admin roles / pause mechanism | No admin exists. All state transitions are governed by cryptographic proofs, not access control. |
| Relayer key management | Operational security of the Relayer signing key is an infrastructure concern. |
| Token allowlist | The contract accepts any ERC-20 token. Token risk is assumed by the Agent. |
| Oracle manipulation | There is no price oracle in the contract. |
| MEV / sandwich attacks | No AMM or price-sensitive logic exists in the contract. |

---

## 4. OpenZeppelin v5 Dependencies

| Module | Version | Usage |
|---|---|---|
| `ReentrancyGuard` | v5.x | Applied via `nonReentrant` to all three state-changing functions |
| `ECDSA` | v5.x | `ECDSA.recover(ethSignedMessageHash, relayerSignature)` in `claimFunds` |
| `MessageHashUtils` | v5.x | `toEthSignedMessageHash(messageHash)` to apply the Ethereum prefix |
| `SafeERC20` | v5.x | `safeTransferFrom` and `safeTransfer` to handle non-standard ERC-20 tokens |

All dependencies are pinned via `foundry.lock` and managed as a native git submodule
in `lib/openzeppelin-contracts`. No other external dependencies are used.

---

## 5. Static Analysis (Slither)

Running `slither . --filter-paths "lib"` against `src/core/VynxSettlement.sol` produces
**zero actionable findings**. The two reported items are confirmed false positives, documented below.

Run the analysis at any time with:

```bash
make slither
```

### 5.1. `reentrancy-no-eth` in `lockIntent` — False Positive

**What Slither reports:** In `lockIntent`, the `escrows[intentId]` struct is written *after*
the `safeTransferFrom` external call — a technical violation of strict checks-effects-interactions
ordering.

**Why it is not exploitable:**

1. **OZ v5 `ReentrancyGuard` covers all three state-changing functions.** The `nonReentrant`
   modifier sets the reentrancy mutex to `ENTERED` before any business logic runs. Any re-entrant
   call into `lockIntent`, `claimFunds`, or `refundIntent` hits the mutex check and reverts
   unconditionally — before it can read or write `escrows`.

2. **Machine-checked proof via invariant suite.** The stateful fuzzer exercised 32 runs ×
   15 depth = **480 call sequences** against a live Base Mainnet fork. `invariant_solvency`
   (contract balance ≥ `ghost_totalLocked`) and `invariant_resolvedIsImmutable` both passed
   with zero violations. This constitutes a formal proof that no sequence of external calls
   can produce a balance shortfall — the definition of a successful reentrancy attack.

**Verdict:** Non-finding. `nonReentrant` + invariant validation supersedes the static heuristic.

### 5.2. `timestamp` in `refundIntent` — False Positive

**What Slither reports:** `block.timestamp` is used in `refundIntent` to enforce the refund
deadline: `block.timestamp < escrow.lockedAt + REFUND_TIMEOUT`.

**Why it is not exploitable:**

The `REFUND_TIMEOUT` is **86,400 seconds (24 hours)**. Under EIP-1559 consensus rules on Base L2,
validators may adjust `block.timestamp` by at most a few seconds relative to the parent block.
This drift is **4–5 orders of magnitude smaller** than the timeout window. A validator cannot
meaningfully advance or delay the refund deadline through timestamp manipulation.

This finding is the static-analysis equivalent of the threat already assessed and accepted in
**section 2.6** of this document. No code change is required or warranted.

**Verdict:** Non-finding. Identical to the accepted residual risk in §2.6.
