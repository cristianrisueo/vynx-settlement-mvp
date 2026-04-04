// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import {IVynxSettlement} from "../interfaces/IVynxSettlement.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {SafeERC20, IERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title VynxSettlement
/// @author VynX Protocol
/// @notice High-frequency escrow contract for the VynX settlement layer on Base L2.
///         Agents lock ERC-20 tokens (e.g. USDC) on-chain; an off-chain Relayer co-signs
///         claims, and a 24-hour timeout guarantees unconditional refunds to the agent.
/// @dev Inherits ReentrancyGuard to protect all state-changing functions.
///      Signature verification uses OpenZeppelin v5 MessageHashUtils + ECDSA.
///      No admin roles, no pause logic, no upgradability — minimal attack surface by design.
contract VynxSettlement is IVynxSettlement, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // =========================================================================
    // State
    // =========================================================================

    /// @notice Immutable address of the trusted off-chain Relayer that co-signs claims.
    /// @dev Set once in the constructor; cannot be rotated post-deployment by design.
    address public immutable relayerSigner;

    /// @notice Duration after which an unresolved escrow can be refunded by the agent.
    uint256 public constant REFUND_TIMEOUT = 24 hours;

    /// @notice Registry of all escrow positions keyed by their unique intent identifier.
    mapping(bytes32 => Escrow) public escrows;

    // =========================================================================
    // Constructor
    // =========================================================================

    /// @notice Deploys the contract and permanently assigns the Relayer signer address.
    /// @param _relayerSigner Address whose private key is held by the off-chain Relayer.
    ///                       Must be non-zero; there is no way to change it after deployment.
    constructor(address _relayerSigner) {
        require(_relayerSigner != address(0), "Invalid signer");
        relayerSigner = _relayerSigner;
    }

    // =========================================================================
    // External Functions
    // =========================================================================

    /// @inheritdoc IVynxSettlement
    function lockIntent(bytes32 intentId, address token, uint256 amount) external nonReentrant {
        // 1. Reject zero-amount deposits early to avoid dust escrows.
        if (amount == 0) revert AmountMustBeGreaterThanZero();

        // 2. Prevent collisions: a non-zero agent field means the slot is occupied.
        if (escrows[intentId].agent != address(0)) revert IntentAlreadyExists();

        // 3. Pull tokens from the caller; SafeERC20 handles non-standard ERC-20 return values.
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);

        // 4. Record the escrow position with the current block timestamp for the refund clock.
        escrows[intentId] =
            Escrow({agent: msg.sender, token: token, amount: amount, lockedAt: block.timestamp, isResolved: false});

        // 5. Emit before returning control so indexers capture the event atomically.
        emit IntentLocked(intentId, msg.sender, token, amount);
    }

    /// @inheritdoc IVynxSettlement
    function claimFunds(bytes32 intentId, address solver, bytes calldata relayerSignature) external nonReentrant {
        // 1. Single SLOAD to warm-cache all escrow fields for subsequent checks.
        Escrow memory escrow = escrows[intentId];

        // 2. A zero agent address means the intentId was never registered.
        if (escrow.agent == address(0)) revert EscrowNotFound();

        // 3. Prevent double-claims and double-refunds via the resolved flag.
        if (escrow.isResolved) revert EscrowAlreadyResolved();

        // 4. Verify that the Relayer authorised exactly this (intentId, solver) pair.
        //    The payload binds both the escrow identity and the recipient to prevent
        //    front-running attacks where an adversary substitutes a different solver address.
        bytes32 messageHash = keccak256(abi.encodePacked(intentId, solver));
        bytes32 ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash);
        address recoveredSigner = ECDSA.recover(ethSignedMessageHash, relayerSignature);
        if (recoveredSigner != relayerSigner) revert InvalidSignature();

        // 5. Mark resolved BEFORE the external transfer to satisfy the checks-effects-interactions
        //    pattern. ReentrancyGuard is a second line of defence.
        escrows[intentId].isResolved = true;

        // 6. Transfer escrowed tokens to the authorised solver.
        IERC20(escrow.token).safeTransfer(solver, escrow.amount);

        // 7. Emit after the transfer so the final settled state is reflected in the event log.
        emit FundsClaimed(intentId, solver, escrow.token, escrow.amount);
    }

    /// @inheritdoc IVynxSettlement
    function refundIntent(bytes32 intentId) external nonReentrant {
        // 1. Single SLOAD to warm-cache all escrow fields for subsequent checks.
        Escrow memory escrow = escrows[intentId];

        // 2. Guard against unregistered or already-resolved escrows.
        if (escrow.agent == address(0)) revert EscrowNotFound();
        if (escrow.isResolved) revert EscrowAlreadyResolved();

        // 3. Enforce the 24-hour cooling-off period before the agent can reclaim funds.
        //    This window gives the Relayer time to settle legitimate intents before a
        //    griefing refund can be triggered.
        if (block.timestamp < escrow.lockedAt + REFUND_TIMEOUT) revert RefundNotReadyYet();

        // 4. Mark resolved BEFORE the external transfer (checks-effects-interactions).
        escrows[intentId].isResolved = true;

        // 5. Return tokens to the original depositor.
        IERC20(escrow.token).safeTransfer(escrow.agent, escrow.amount);

        // 6. Emit after the transfer to log the final settled state.
        emit IntentRefunded(intentId, escrow.agent, escrow.token, escrow.amount);
    }
}
