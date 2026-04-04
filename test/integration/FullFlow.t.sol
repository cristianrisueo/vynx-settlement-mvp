// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import {SettlementTestBase} from "../SettlementTestBase.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title FullFlowIntegrationTest
/// @author VynX Protocol
/// @notice End-to-end integration tests simulating realistic settlement scenarios.
///         Each test exercises a complete lifecycle: lock → resolve (claim or refund).
/// @dev Relies on a Base Mainnet fork and the real USDC contract.
///      Relayer signatures are generated with vm.sign() using a fixed test key.
contract FullFlowIntegrationTest is SettlementTestBase {
    // =========================================================================
    // Happy path: lock → Relayer signs → solver claims
    // =========================================================================

    /// @notice A solver successfully claims funds after the Relayer co-signs the intent.
    function test_fullHappyPath_lockClaimSolver() public {
        // --- Lock ---
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        assertEq(IERC20(USDC).balanceOf(address(settlement)), DEFAULT_AMOUNT, "contract should hold tokens after lock");
        assertEq(IERC20(USDC).balanceOf(agent), 0, "agent balance should be zero after lock");

        // --- Off-chain Relayer signs the (intentId, solver) pair ---
        bytes memory sig = _signClaim(RELAYER_PK, INTENT_ID, solver);

        // --- Claim (anyone can call; authorisation is proven by the signature) ---
        settlement.claimFunds(INTENT_ID, solver, sig);

        assertEq(IERC20(USDC).balanceOf(solver), DEFAULT_AMOUNT, "solver should have received tokens");
        assertEq(IERC20(USDC).balanceOf(address(settlement)), 0, "contract should be fully drained");

        (,,,, bool _isResolved) = settlement.escrows(INTENT_ID);
        assertTrue(_isResolved, "escrow must be marked resolved after claim");
    }

    // =========================================================================
    // Refund path: lock → 24-hour timeout → agent reclaims
    // =========================================================================

    /// @notice An agent successfully reclaims their tokens once the 24-hour window elapses.
    function test_fullRefundPath_lockWarpRefund() public {
        // --- Lock ---
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        (,,, uint256 lockedAt,) = settlement.escrows(INTENT_ID);

        // --- Simulate the passage of 24+ hours with no Relayer settlement ---
        vm.warp(lockedAt + settlement.REFUND_TIMEOUT() + 1);

        // --- Agent triggers the refund ---
        settlement.refundIntent(INTENT_ID);

        assertEq(IERC20(USDC).balanceOf(agent), DEFAULT_AMOUNT, "agent should be fully restored");
        assertEq(IERC20(USDC).balanceOf(address(settlement)), 0, "contract should be fully drained");

        (,,,, bool _isResolved) = settlement.escrows(INTENT_ID);
        assertTrue(_isResolved, "escrow must be marked resolved after refund");
    }

    // =========================================================================
    // Multi-intent: claim one, refund the other
    // =========================================================================

    /// @notice Two concurrent intents are resolved by different paths:
    ///         the first is claimed by a solver, the second is refunded to the agent.
    ///         The contract must be completely drained at the end.
    function test_multiIntent_claimOneRefundOther() public {
        bytes32 intentA = keccak256("intent-a");
        bytes32 intentB = keccak256("intent-b");

        // Fund agent with enough USDC for two simultaneous locks.
        deal(USDC, agent, 2 * DEFAULT_AMOUNT);
        // Approval is already type(uint256).max from setUp.

        // --- Lock both intents ---
        vm.startPrank(agent);
        settlement.lockIntent(intentA, USDC, DEFAULT_AMOUNT);
        settlement.lockIntent(intentB, USDC, DEFAULT_AMOUNT);
        vm.stopPrank();

        assertEq(IERC20(USDC).balanceOf(address(settlement)), 2 * DEFAULT_AMOUNT);

        // --- Claim intentA with a valid Relayer signature ---
        bytes memory sigA = _signClaim(RELAYER_PK, intentA, solver);
        settlement.claimFunds(intentA, solver, sigA);

        assertEq(IERC20(USDC).balanceOf(solver), DEFAULT_AMOUNT, "solver should have received intentA tokens");
        assertEq(IERC20(USDC).balanceOf(address(settlement)), DEFAULT_AMOUNT, "one intent still locked");

        // --- Warp past the timeout and refund intentB ---
        (,,, uint256 lockedAtB,) = settlement.escrows(intentB);
        vm.warp(lockedAtB + settlement.REFUND_TIMEOUT() + 1);

        settlement.refundIntent(intentB);

        assertEq(IERC20(USDC).balanceOf(agent), DEFAULT_AMOUNT, "agent should have received intentB refund");
        assertEq(IERC20(USDC).balanceOf(address(settlement)), 0, "contract must be fully drained");

        // Both escrows must be permanently resolved.
        (,,,, bool resolvedA) = settlement.escrows(intentA);
        (,,,, bool resolvedB) = settlement.escrows(intentB);
        assertTrue(resolvedA, "intentA must be resolved");
        assertTrue(resolvedB, "intentB must be resolved");
    }
}
