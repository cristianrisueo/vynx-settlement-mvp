# VynX Settlement — System Architecture

## 1. Overview

VynX Settlement is a **single-contract, trust-minimised escrow layer** deployed on Base Mainnet.
Its sole responsibility is to lock ERC-20 tokens on-chain on behalf of an Agent (driven by an
AgentKit caller), hold them until a trusted off-chain Relayer cryptographically authorises a
disbursement, and guarantee an unconditional refund path once a 24-hour safety window has elapsed.

The design intentionally eliminates every feature that is not required to fulfil this narrow
contract: there are no admin roles, no pause mechanism, no proxy pattern, no upgradability, and
no on-chain auction or routing logic. Complexity is delegated to the Relayer (implemented as a
Go microservice on the hot path), keeping the on-chain attack surface as small as possible.

## 2. Design Principles

| Principle | Implementation |
|---|---|
| Minimal attack surface | No admin, no pause, no upgradeability — one immutable deployment |
| Immutable Relayer binding | `relayerSigner` is set in the constructor and cannot be rotated |
| CEI + ReentrancyGuard | State written before every external token transfer; OZ guard as second line |
| 24-hour safety timeout | `REFUND_TIMEOUT = 24 hours`; enforced with `block.timestamp >= lockedAt + REFUND_TIMEOUT` |
| No mock tokens | All tests fork Base Mainnet and use the production USDC contract |
| Gas target | Every operation targets less than $0.01 on Base L2 |

## 3. Component Diagram

```mermaid
graph TD
    subgraph Off-chain
        A[Agent / AgentKit Caller]
        R[Relayer Service - Go]
        S[Solver]
    end

    subgraph On-chain - Base Mainnet
        VS[VynxSettlement.sol]
        USDC[USDC ERC-20\n0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913]
    end

    A -- "lockIntent(intentId, USDC, amount)" --> VS
    VS -- "safeTransferFrom(agent → contract)" --> USDC

    R -- "signs keccak256(intentId, solver)" --> R
    R -- "off-chain delivery of signature" --> S

    S -- "claimFunds(intentId, solver, sig)" --> VS
    VS -- "safeTransfer(contract → solver)" --> USDC

    A -- "refundIntent(intentId) after 24h" --> VS
    VS -- "safeTransfer(contract → agent)" --> USDC
```

## 4. Data Flow

### 4.1. Lock Phase

1. The Agent calls `lockIntent(intentId, token, amount)` on `VynxSettlement`.
2. The contract validates `amount > 0` and that the `intentId` slot is unoccupied.
3. `SafeERC20.safeTransferFrom` pulls `amount` tokens from the Agent into the contract.
4. An `Escrow` struct is written to `escrows[intentId]` with `isResolved = false`.
5. `IntentLocked` is emitted.

### 4.2. Claim Phase

1. The off-chain Relayer signs `keccak256(abi.encodePacked(intentId, solver))` with the
   Ethereum signed-message prefix applied via `MessageHashUtils.toEthSignedMessageHash`.
2. The Solver (or any caller) submits `claimFunds(intentId, solver, relayerSignature)`.
3. The contract recovers the signer via `ECDSA.recover` and asserts it equals `relayerSigner`.
4. `escrows[intentId].isResolved` is set to `true` **before** the transfer (CEI pattern).
5. `SafeERC20.safeTransfer` sends the full `amount` to `solver`.
6. `FundsClaimed` is emitted.

### 4.3. Refund Phase

1. If no claim occurs within 24 hours, the Agent calls `refundIntent(intentId)`.
2. The contract asserts `block.timestamp >= escrow.lockedAt + REFUND_TIMEOUT`.
3. `isResolved` is set to `true` before the transfer.
4. Tokens are returned to `escrow.agent`.
5. `IntentRefunded` is emitted.

## 5. Key Design Decisions

### 5.1. No Admin Roles

There is no `owner`, `pauser`, or governance address. Once deployed, the contract behaves
identically for every caller. This eliminates the entire class of admin-key-compromise attacks.

### 5.2. Immutable Relayer Signer

`relayerSigner` is stored as a Solidity `immutable`, meaning it is embedded in the contract
bytecode at construction time. Rotating the signer requires deploying a new contract. This
makes the trust model explicit and auditable: a single off-chain key controls disbursement
authorisation for the lifetime of a given deployment.

### 5.3. CEI + ReentrancyGuard

Every state-changing function follows the Checks-Effects-Interactions pattern: validation is
performed first, `isResolved` is set to `true` before any external call, and token transfers
occur last. OpenZeppelin's `ReentrancyGuard` provides a second, independent defence. Together
these two mechanisms make reentrancy attacks impossible regardless of the token contract's
behaviour.

### 5.4. 24-Hour Refund Timeout

The timeout is hardcoded as `24 hours` (86,400 seconds). The boundary check is inclusive
(`block.timestamp >= lockedAt + REFUND_TIMEOUT`), meaning the Agent can trigger a refund at
exactly the deadline. This window gives the Relayer sufficient time to settle legitimate intents
while capping the maximum capital lockup period for the Agent.

### 5.5. OpenZeppelin v5 Only

All security-critical utilities — `ECDSA`, `MessageHashUtils`, `SafeERC20`, and
`ReentrancyGuard` — are sourced exclusively from OpenZeppelin Contracts v5, managed as a
native git submodule. No npm, no Hardhat dependencies.
