# VynX Settlement — Contract Specification

## 1. Deployment Constants

| Parameter | Value |
|---|---|
| Network | Base Mainnet (Chain ID 8453) |
| Solidity Version | `0.8.33` |
| USDC Address | `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913` |
| Refund Timeout | `86400` seconds (24 hours) |
| OZ Version | v5.x (git submodule) |

---

## 2. Interface: `IVynxSettlement`

**File:** `src/interfaces/IVynxSettlement.sol`

### 2.1. Data Structures

#### `Escrow`

Represents a single locked escrow position. The `isResolved` flag is the single gate for
both claim and refund paths. Once set to `true` it is permanently immutable.

| Field | Type | Description |
|---|---|---|
| `agent` | `address` | Address of the participant that locked the funds (AgentKit caller). A zero value indicates an unregistered slot. |
| `token` | `address` | ERC-20 token contract address locked into this escrow (e.g. USDC on Base Mainnet). |
| `amount` | `uint256` | Token units locked inside this escrow. Always greater than zero for any registered escrow. |
| `lockedAt` | `uint256` | Block timestamp recorded at lock time. Used to compute the refund deadline: `lockedAt + REFUND_TIMEOUT`. |
| `isResolved` | `bool` | `true` if the escrow has been settled via `claimFunds` or `refundIntent`. Once `true`, never reverts to `false`. |

### 2.2. Events

#### `IntentLocked`

Emitted when an agent successfully locks tokens into escrow.

```solidity
event IntentLocked(
    bytes32 indexed intentId,
    address indexed agent,
    address indexed token,
    uint256 amount
);
```

| Parameter | Indexed | Description |
|---|---|---|
| `intentId` | Yes | Unique identifier for this settlement intent. |
| `agent` | Yes | Address of the participant who deposited the funds. |
| `token` | Yes | ERC-20 token address that was locked. |
| `amount` | No | Token units deposited into the escrow. |

#### `FundsClaimed`

Emitted when a solver successfully claims escrowed funds using a Relayer signature.

```solidity
event FundsClaimed(
    bytes32 indexed intentId,
    address indexed solver,
    address token,
    uint256 amount
);
```

| Parameter | Indexed | Description |
|---|---|---|
| `intentId` | Yes | Unique identifier of the settled intent. |
| `solver` | Yes | Address that received the escrowed tokens. |
| `token` | No | ERC-20 token address that was transferred. |
| `amount` | No | Token units transferred to the solver. |

#### `IntentRefunded`

Emitted when an agent reclaims their locked tokens after the refund timeout expires.

```solidity
event IntentRefunded(
    bytes32 indexed intentId,
    address indexed agent,
    address token,
    uint256 amount
);
```

| Parameter | Indexed | Description |
|---|---|---|
| `intentId` | Yes | Unique identifier of the refunded intent. |
| `agent` | Yes | Address of the original depositor who received the refund. |
| `token` | No | ERC-20 token address that was returned. |
| `amount` | No | Token units returned to the agent. |

### 2.3. Custom Errors

| Error | Selector | Condition |
|---|---|---|
| `IntentAlreadyExists()` | — | `lockIntent` called with an `intentId` whose `escrows[intentId].agent != address(0)`. |
| `AmountMustBeGreaterThanZero()` | — | `lockIntent` called with `amount == 0`. |
| `EscrowAlreadyResolved()` | — | `claimFunds` or `refundIntent` called on an escrow where `isResolved == true`. |
| `InvalidSignature()` | — | ECDSA recovery in `claimFunds` yields an address other than `relayerSigner`. |
| `RefundNotReadyYet()` | — | `refundIntent` called before `block.timestamp >= escrow.lockedAt + REFUND_TIMEOUT`. |
| `EscrowNotFound()` | — | `claimFunds` or `refundIntent` called with an `intentId` where `escrows[intentId].agent == address(0)`. |

### 2.4. Functions

#### `lockIntent`

```solidity
function lockIntent(bytes32 intentId, address token, uint256 amount) external;
```

Locks `amount` tokens into escrow for the given `intentId`.

| Parameter | Type | Description |
|---|---|---|
| `intentId` | `bytes32` | Unique identifier for this settlement intent. Must not already exist in the `escrows` mapping. |
| `token` | `address` | ERC-20 token to lock (e.g. USDC on Base Mainnet). |
| `amount` | `uint256` | Token units to lock. Must be greater than zero. |

**Reverts:** `AmountMustBeGreaterThanZero`, `IntentAlreadyExists`  
**Emits:** `IntentLocked`

#### `claimFunds`

```solidity
function claimFunds(bytes32 intentId, address solver, bytes calldata relayerSignature) external;
```

Releases escrowed funds to `solver` after validating a Relayer ECDSA signature.

| Parameter | Type | Description |
|---|---|---|
| `intentId` | `bytes32` | The identifier of the escrow to settle. |
| `solver` | `address` | Address that will receive the escrowed tokens. |
| `relayerSignature` | `bytes` | 65-byte ECDSA signature (r \|\| s \|\| v) produced by `relayerSigner` over `keccak256(abi.encodePacked(intentId, solver))` with the Ethereum signed-message prefix applied. |

**Reverts:** `EscrowNotFound`, `EscrowAlreadyResolved`, `InvalidSignature`  
**Emits:** `FundsClaimed`

#### `refundIntent`

```solidity
function refundIntent(bytes32 intentId) external;
```

Returns escrowed tokens to the original agent after the 24-hour timeout has elapsed.

| Parameter | Type | Description |
|---|---|---|
| `intentId` | `bytes32` | The identifier of the escrow to refund. |

**Reverts:** `EscrowNotFound`, `EscrowAlreadyResolved`, `RefundNotReadyYet`  
**Emits:** `IntentRefunded`

---

## 3. Implementation: `VynxSettlement`

**File:** `src/core/VynxSettlement.sol`  
**Inherits:** `IVynxSettlement`, `ReentrancyGuard` (OpenZeppelin v5)

### 3.1. State Variables

| Variable | Type | Visibility | Description |
|---|---|---|---|
| `relayerSigner` | `address` | `public immutable` | Address whose private key is held by the off-chain Relayer. Set once in the constructor; immutable by design. |
| `REFUND_TIMEOUT` | `uint256` | `public constant` | Hard-coded to `24 hours` (86,400 seconds). |
| `escrows` | `mapping(bytes32 => Escrow)` | `public` | Registry of all escrow positions keyed by their unique intent identifier. |

### 3.2. Constructor

```solidity
constructor(address _relayerSigner)
```

| Parameter | Description |
|---|---|
| `_relayerSigner` | Address of the trusted Relayer signer. Reverts with `"Invalid signer"` if the zero address is supplied. |

### 3.3. `lockIntent` — Implementation Detail

Execution order:
1. Revert `AmountMustBeGreaterThanZero` if `amount == 0`.
2. Revert `IntentAlreadyExists` if `escrows[intentId].agent != address(0)`.
3. Call `IERC20(token).safeTransferFrom(msg.sender, address(this), amount)`.
4. Write `Escrow{agent: msg.sender, token: token, amount: amount, lockedAt: block.timestamp, isResolved: false}` to `escrows[intentId]`.
5. Emit `IntentLocked`.

### 3.4. `claimFunds` — Implementation Detail

Execution order:
1. Load `Escrow memory escrow = escrows[intentId]` (single SLOAD to warm-cache all fields).
2. Revert `EscrowNotFound` if `escrow.agent == address(0)`.
3. Revert `EscrowAlreadyResolved` if `escrow.isResolved`.
4. Compute `messageHash = keccak256(abi.encodePacked(intentId, solver))`.
5. Compute `ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash)`.
6. Recover `recoveredSigner = ECDSA.recover(ethSignedMessageHash, relayerSignature)`.
7. Revert `InvalidSignature` if `recoveredSigner != relayerSigner`.
8. Set `escrows[intentId].isResolved = true` (CEI: effects before interactions).
9. Call `IERC20(escrow.token).safeTransfer(solver, escrow.amount)`.
10. Emit `FundsClaimed`.

### 3.5. `refundIntent` — Implementation Detail

Execution order:
1. Load `Escrow memory escrow = escrows[intentId]` (single SLOAD).
2. Revert `EscrowNotFound` if `escrow.agent == address(0)`.
3. Revert `EscrowAlreadyResolved` if `escrow.isResolved`.
4. Revert `RefundNotReadyYet` if `block.timestamp < escrow.lockedAt + REFUND_TIMEOUT`.
5. Set `escrows[intentId].isResolved = true` (CEI).
6. Call `IERC20(escrow.token).safeTransfer(escrow.agent, escrow.amount)`.
7. Emit `IntentRefunded`.
