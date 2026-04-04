// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

/// @title IVynxSettlement
/// @author VynX Protocol
/// @notice Interface for the VynxSettlement escrow contract that enables high-frequency,
///         trust-minimised settlement on Base L2. Agents lock funds on-chain; a trusted
///         off-chain Relayer co-signs claims, and a 24-hour timeout guarantees refunds.
/// @dev All state-changing functions are protected by ReentrancyGuard in the implementation.
///      Signature verification relies on OpenZeppelin v5 ECDSA + MessageHashUtils utilities.
interface IVynxSettlement {
    // =========================================================================
    // Data Structures
    // =========================================================================

    /// @notice Represents a single locked escrow position.
    /// @dev `isResolved` is the single flag that gates both claim and refund paths.
    ///      Once set to `true` it can never be reverted, enforcing the immutability invariant.
    /// @param agent     Address of the participant that locked the funds (AgentKit caller).
    /// @param token     ERC-20 token contract address (e.g. real USDC on Base Mainnet).
    /// @param amount    Token units locked inside this escrow.
    /// @param lockedAt  Block timestamp recorded at lock time; used to compute the refund deadline.
    /// @param isResolved True if the escrow has been settled via `claimFunds` or `refundIntent`.
    struct Escrow {
        address agent;
        address token;
        uint256 amount;
        uint256 lockedAt;
        bool isResolved;
    }

    // =========================================================================
    // Events
    // =========================================================================

    /// @notice Emitted when an agent successfully locks tokens into escrow.
    /// @param intentId Unique identifier for this settlement intent.
    /// @param agent    Address of the participant who deposited the funds.
    /// @param token    ERC-20 token address that was locked.
    /// @param amount   Token units deposited into the escrow.
    event IntentLocked(bytes32 indexed intentId, address indexed agent, address indexed token, uint256 amount);

    /// @notice Emitted when a solver successfully claims escrowed funds using a Relayer signature.
    /// @param intentId Unique identifier of the settled intent.
    /// @param solver   Address that received the escrowed tokens.
    /// @param token    ERC-20 token address that was transferred.
    /// @param amount   Token units transferred to the solver.
    event FundsClaimed(bytes32 indexed intentId, address indexed solver, address token, uint256 amount);

    /// @notice Emitted when an agent reclaims their locked tokens after the refund timeout expires.
    /// @param intentId Unique identifier of the refunded intent.
    /// @param agent    Address of the original depositor who received the refund.
    /// @param token    ERC-20 token address that was returned.
    /// @param amount   Token units returned to the agent.
    event IntentRefunded(bytes32 indexed intentId, address indexed agent, address token, uint256 amount);

    // =========================================================================
    // Custom Errors
    // =========================================================================

    /// @notice Reverts when `lockIntent` is called with an `intentId` that already has an
    ///         active escrow position (i.e. `escrows[intentId].agent != address(0)`).
    error IntentAlreadyExists();

    /// @notice Reverts when `lockIntent` is called with `amount == 0`.
    error AmountMustBeGreaterThanZero();

    /// @notice Reverts when `claimFunds` or `refundIntent` is called on an escrow that has
    ///         already been settled (`isResolved == true`).
    error EscrowAlreadyResolved();

    /// @notice Reverts when the recovered ECDSA signer does not match `relayerSigner`.
    error InvalidSignature();

    /// @notice Reverts when `refundIntent` is called before `lockedAt + REFUND_TIMEOUT` has elapsed.
    error RefundNotReadyYet();

    /// @notice Reverts when `claimFunds` or `refundIntent` is called with an `intentId` that has
    ///         never been registered (i.e. `escrows[intentId].agent == address(0)`).
    error EscrowNotFound();

    // =========================================================================
    // Functions
    // =========================================================================

    /// @notice Locks `amount` tokens into escrow for a given `intentId`.
    /// @dev Pulls tokens from `msg.sender` via `safeTransferFrom`. Records the caller as the
    ///      escrow agent and snapshots `block.timestamp` for the refund deadline calculation.
    /// @param intentId Unique identifier for this settlement intent; must not already exist.
    /// @param token    ERC-20 token address to lock (e.g. USDC on Base Mainnet).
    /// @param amount   Token units to lock; must be greater than zero.
    function lockIntent(bytes32 intentId, address token, uint256 amount) external;

    /// @notice Releases escrowed funds to `solver` after validating a Relayer ECDSA signature.
    /// @dev The signed payload is `keccak256(abi.encodePacked(intentId, solver))`, prefixed with
    ///      the Ethereum signed message header via `MessageHashUtils.toEthSignedMessageHash`.
    /// @param intentId         The identifier of the escrow to settle.
    /// @param solver           Address that will receive the escrowed tokens.
    /// @param relayerSignature 65-byte ECDSA signature produced by `relayerSigner`.
    function claimFunds(bytes32 intentId, address solver, bytes calldata relayerSignature) external;

    /// @notice Returns escrowed tokens to the original agent after the 24-hour timeout has passed.
    /// @dev Can only be called once `block.timestamp >= escrow.lockedAt + REFUND_TIMEOUT`.
    ///      Sets `isResolved = true` before the transfer to prevent reentrancy exploitation.
    /// @param intentId The identifier of the escrow to refund.
    function refundIntent(bytes32 intentId) external;
}
