// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {VynxSettlement} from "../../src/core/VynxSettlement.sol";

/// @title Handler
/// @author VynX Protocol
/// @notice Invariant test handler for VynxSettlement.
///         Wraps every state-changing function with ghost-variable bookkeeping so the
///         invariant suite can verify global properties without traversing unbounded storage.
/// @dev Extends CommonBase + StdCheats + StdUtils to access vm cheat codes and deal().
contract Handler is CommonBase, StdCheats, StdUtils {
    // =========================================================================
    // Constants
    // =========================================================================

    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    /// @dev Anvil account #0 private key — matches the relayerSigner deployed in setUp.
    uint256 internal constant RELAYER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    // =========================================================================
    // Immutables
    // =========================================================================

    VynxSettlement public immutable settlement;
    address public immutable agent;
    address public immutable solver;

    // =========================================================================
    // Ghost variables
    // =========================================================================

    /// @notice Running sum of all unresolved escrow amounts currently held by the contract.
    ///         Decremented on each successful claim or refund.
    uint256 public ghost_totalLocked;

    // =========================================================================
    // Intent tracking (for invariant iteration)
    // =========================================================================

    /// @dev All intentIds that were successfully locked, in insertion order.
    bytes32[] public lockedIntentIds;
    mapping(bytes32 => bool) internal _intentRegistered;

    /// @dev All intentIds that have been resolved (claimed or refunded).
    bytes32[] public resolvedIntentIds;
    mapping(bytes32 => bool) internal _intentResolved;

    // =========================================================================
    // Constructor
    // =========================================================================

    constructor(VynxSettlement _settlement, address _agent, address _solver) {
        settlement = _settlement;
        agent = _agent;
        solver = _solver;
    }

    // =========================================================================
    // Handler actions
    // =========================================================================

    /// @notice Attempt to lock a new escrow. Skips if the intentId is already registered
    ///         or the amount is zero, so the fuzzer never generates a known-revert path.
    /// @param intentId Arbitrary identifier; collision-checked before calling lockIntent.
    /// @param rawAmount Token amount typed as uint96 to stay within safe USDC arithmetic bounds.
    function callLockIntent(bytes32 intentId, uint96 rawAmount) external {
        uint256 amount = uint256(rawAmount);
        if (amount == 0) return;
        if (_intentRegistered[intentId]) return;

        // Seed agent with exactly the required amount and refresh the unlimited approval.
        deal(USDC, agent, amount);
        vm.prank(agent);
        IERC20(USDC).approve(address(settlement), type(uint256).max);

        vm.prank(agent);
        settlement.lockIntent(intentId, USDC, amount);

        // Mirror the on-chain state in the ghost variable.
        ghost_totalLocked += amount;
        lockedIntentIds.push(intentId);
        _intentRegistered[intentId] = true;
    }

    /// @notice Attempt to claim an unresolved escrow with a valid Relayer signature.
    ///         Silently returns if no intents have been locked or the selected one is resolved.
    /// @param intentIdx Fuzzer-supplied index; bounded to the valid range internally.
    function callClaimFunds(uint256 intentIdx) external {
        if (lockedIntentIds.length == 0) return;
        bytes32 intentId = lockedIntentIds[intentIdx % lockedIntentIds.length];

        (,, uint256 amount,, bool isResolved) = settlement.escrows(intentId);
        if (isResolved) return;

        bytes memory sig = _signClaim(RELAYER_PK, intentId, solver);
        settlement.claimFunds(intentId, solver, sig);

        ghost_totalLocked -= amount;
        _markResolved(intentId);
    }

    /// @notice Attempt to refund an unresolved escrow after warping past its timeout.
    ///         Silently returns if no intents have been locked or the selected one is resolved.
    /// @param intentIdx Fuzzer-supplied index; bounded to the valid range internally.
    function callRefundIntent(uint256 intentIdx) external {
        if (lockedIntentIds.length == 0) return;
        bytes32 intentId = lockedIntentIds[intentIdx % lockedIntentIds.length];

        (,, uint256 amount, uint256 lockedAt, bool isResolved) = settlement.escrows(intentId);
        if (isResolved) return;

        // Advance block time past the 24-hour refund window.
        vm.warp(lockedAt + settlement.REFUND_TIMEOUT() + 1);
        settlement.refundIntent(intentId);

        ghost_totalLocked -= amount;
        _markResolved(intentId);
    }

    // =========================================================================
    // View helpers (consumed by Invariants.t.sol)
    // =========================================================================

    /// @notice Returns the total number of intent identifiers that have been successfully locked
    ///         through this handler, including those that were subsequently resolved.
    /// @return The length of the `lockedIntentIds` array.
    function lockedIntentIdsLength() external view returns (uint256) {
        return lockedIntentIds.length;
    }

    /// @notice Returns the total number of intent identifiers that have been resolved (claimed or
    ///         refunded) through this handler during the current invariant run.
    /// @return The length of the `resolvedIntentIds` array.
    function resolvedIntentIdsLength() external view returns (uint256) {
        return resolvedIntentIds.length;
    }

    // =========================================================================
    // Internal helpers
    // =========================================================================

    /// @dev Builds a 65-byte Relayer signature for (intentId, solver) identical to
    ///      SettlementTestBase._signClaim. Must pass the already-prefixed ethSignedMessageHash
    ///      to vm.sign — NOT the raw keccak hash — because the contract uses
    ///      MessageHashUtils.toEthSignedMessageHash internally before calling ECDSA.recover.
    function _signClaim(uint256 pk, bytes32 intentId, address _solver) internal pure returns (bytes memory) {
        bytes32 messageHash = keccak256(abi.encodePacked(intentId, _solver));
        bytes32 ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, ethSignedMessageHash);
        return abi.encodePacked(r, s, v);
    }

    /// @dev Registers `intentId` in the resolved ghost set exactly once.
    ///      Idempotent: subsequent calls for the same identifier are silently ignored,
    ///      preventing duplicate entries that would skew the invariant iteration count.
    function _markResolved(bytes32 intentId) internal {
        if (!_intentResolved[intentId]) {
            _intentResolved[intentId] = true;
            resolvedIntentIds.push(intentId);
        }
    }
}
