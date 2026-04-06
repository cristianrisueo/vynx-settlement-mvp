# VynX Origin Lock — System Architecture

## 1. Thesis

VynX Origin Lock is the **Headless Settlement Layer** for the Machine-to-Machine (M2M) Economy.

It is not a general-purpose escrow. It is not a multisig. It is a **cryptographic state machine** with exactly three transitions, zero admin surface, and an unbreakable capital guarantee — engineered to be the settlement primitive that agentic protocols are built on top of, not alongside.

The design mandate is brutal simplicity: every feature that is not required to enforce the **Trustless SLA** has been deliberately removed. Complexity that does not exist cannot be exploited.

---

## 2. Design Principles

| Principle | Implementation |
|---|---|
| **Minimal attack surface** | No admin, no pause, no upgradeability — one immutable deployment per Relayer key |
| **Capital Hostage guarantee** | Funds cannot leave the contract without a valid Relayer ECDSA signature or a 24-hour timeout — no exceptions |
| **Immutable Relayer binding** | `relayerSigner` is a Solidity `immutable`, embedded in bytecode at construction and unrotatable for the lifetime of the deployment |
| **CEI + ReentrancyGuard** | State is fully resolved before every external token transfer; OZ `ReentrancyGuard` provides a second, independent defence |
| **Trustless SLA enforcement** | `REFUND_TIMEOUT = 24 hours` is hardcoded; the Agent's capital is unconditionally recoverable at the exact deadline — no Relayer cooperation required |
| **Fork-first testing** | All tests execute against a live Base Mainnet fork using the production USDC contract — no mock tokens, no synthetic state |
| **Sub-cent execution economics** | Every operation is engineered to cost less than $0.01 on Base L2, enabling **HFT Mindset** throughput for high-frequency agentic workflows |

---

## 3. Component Diagram

```mermaid
graph TD
    subgraph Off-chain
        A[Agent / AgentKit Caller]
        R[Relayer Service - Go microservice]
        S[Solver]
    end

    subgraph On-chain - Base Mainnet
        VS[VynxSettlement.sol\nOrigin Lock]
        USDC[USDC ERC-20\n0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913]
    end

    A -- "lockIntent(intentId, USDC, amount)" --> VS
    VS -- "safeTransferFrom(agent → contract)" --> USDC

    R -- "signs keccak256(intentId, solver)" --> R
    R -- "off-chain signature delivery" --> S

    S -- "claimFunds(intentId, solver, sig)" --> VS
    VS -- "safeTransfer(contract → solver)" --> USDC

    A -- "refundIntent(intentId) after 24h" --> VS
    VS -- "safeTransfer(contract → agent)" --> USDC
```

The **Relayer Service** is the sole off-chain authority. It is a stateless Go microservice on the hot path — it signs disbursement payloads but holds no capital and controls no on-chain keys beyond its ECDSA signing key. Its authority is scoped, bounded, and auditable.

---

## 4. Settlement State Machine

Origin Lock enforces a strict, linear lifecycle for every intent. There are **no cycles, no partial states, and no escape hatches**.

```
LOCKED ──────────────────────────────────────► CLAIMED
  │                                         (Relayer sig)
  │
  └────── (24h elapsed) ────────────────────► REFUNDED
```

Once an `intentId` slot transitions to `isResolved = true`, it is permanently closed. The slot cannot be reused. Capital Hostage is lifted exactly once, in exactly one direction.

### 4.1. Lock Phase — Capital Enters the Vault

1. The Agent calls `lockIntent(intentId, token, amount)` on `VynxSettlement`.
2. The contract validates `amount > 0` and that the `intentId` slot is unoccupied.
3. `SafeERC20.safeTransferFrom` pulls `amount` tokens from the Agent into the Origin Lock vault.
4. An `Escrow` struct is written to `escrows[intentId]` with `isResolved = false`.
5. `IntentLocked` is emitted. **Capital is now hostage.**

### 4.2. Claim Phase — Cryptographic Release

1. The off-chain Relayer signs `keccak256(abi.encodePacked(intentId, solver))` with the Ethereum signed-message prefix applied via `MessageHashUtils.toEthSignedMessageHash`.
2. The Solver (or any permissionless caller) submits `claimFunds(intentId, solver, relayerSignature)`.
3. The contract recovers the signer via `ECDSA.recover` and asserts it equals `relayerSigner`.
4. `escrows[intentId].isResolved` is set to `true` **before** the transfer (strict CEI).
5. `SafeERC20.safeTransfer` releases the full `amount` to `solver`.
6. `FundsClaimed` is emitted.

### 4.3. Refund Phase — Trustless SLA Enforcement

1. If no claim occurs within 24 hours, the Agent calls `refundIntent(intentId)`.
2. The contract asserts `block.timestamp >= escrow.lockedAt + REFUND_TIMEOUT`.
3. `isResolved` is set to `true` before the transfer (strict CEI).
4. Tokens are returned unconditionally to `escrow.agent`.
5. `IntentRefunded` is emitted. **The Relayer's authority has expired.**

---

## 5. Key Design Decisions

### 5.1. Zero Admin Surface

There is no `owner`, no `pauser`, no `governance` address, and no multisig. Once deployed, the contract executes identically for every caller in every context for the rest of its existence. This eliminates the **entire class of admin-key-compromise attacks** — the most common vector for high-value DeFi exploits — by construction.

### 5.2. Immutable Relayer Binding

`relayerSigner` is a Solidity `immutable`, embedded directly into the contract bytecode at construction time. There is no setter, no rotation mechanism, and no governance path to change it. Rotating the signing key requires deploying a new contract instance.

This is an intentional **trust model constraint**, not a limitation. It makes the authority surface fully auditable: a specific off-chain key controls disbursement authorisation for the lifetime of a specific deployment. Verifying the trust model requires a single `etherscan` lookup, not a governance audit.

### 5.3. CEI + ReentrancyGuard: Defence in Depth

Every state-changing function follows the **Checks-Effects-Interactions** pattern without exception: all validation is performed first, `isResolved` is written to `true` before any external call, and token transfers are the final operation. OpenZeppelin's `ReentrancyGuard` provides a second, fully independent line of defence.

The combination makes reentrancy attacks **structurally impossible** regardless of the token contract's implementation — including non-standard ERC-20s with callback hooks.

### 5.4. Hardcoded 24-Hour Trustless SLA

`REFUND_TIMEOUT = 24 hours` (86,400 seconds) is a compile-time constant. It cannot be extended, shortened, or suspended by any party. The boundary check is inclusive (`block.timestamp >= lockedAt + REFUND_TIMEOUT`), meaning the Agent can trigger a refund at the exact deadline without needing to wait for a subsequent block.

This design choice reflects a core protocol value: **the Agent's capital guarantee must not depend on Relayer liveness or cooperation**. The Trustless SLA is self-enforcing.

### 5.5. OpenZeppelin v5 — No External Runtime Dependencies

All security-critical utilities are sourced exclusively from OpenZeppelin Contracts v5, vendored as a native git submodule. There are no npm dependencies, no Hardhat runtime, and no external package registry calls in the build pipeline. The security properties of the contract derive from audited, battle-tested primitives — not bespoke implementations.

---

## 6. Gas Architecture

Base L2 economics change the calculus for on-chain logic. With execution costs an order of magnitude below Ethereum mainnet, the cost constraint is not gas units — it is **calldata posted to L1**.

Origin Lock is optimised accordingly:

- **Compact storage layout.** The `Escrow` struct is packed into two storage slots.
- **No on-chain routing logic.** Solver selection, intent matching, and fee computation are off-chain responsibilities delegated to the Relayer and Agent.
- **Minimal event payloads.** Events carry only the data required for off-chain indexing — no redundant fields.

**Target: every `lockIntent`, `claimFunds`, and `refundIntent` call costs less than $0.01 at Base L2 gas prices.** This sub-cent execution model is what makes Origin Lock viable as the settlement primitive for high-frequency agentic throughput.
