// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import {SettlementTestBase} from "../SettlementTestBase.sol";
import {IVynxSettlement} from "../../src/interfaces/IVynxSettlement.sol";
import {VynxSettlement} from "../../src/core/VynxSettlement.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title VynxSettlementUnitTest
/// @author VynX Protocol
/// @notice Isolated unit tests covering every revert path and every success path
///         for the three core functions of VynxSettlement.
/// @dev All token interactions use the real USDC on a Base Mainnet fork.
///      No MockERC20 is used anywhere in this file.
contract VynxSettlementUnitTest is SettlementTestBase {
    // =========================================================================
    // Constructor
    // =========================================================================

    /// @notice Verifies that the constructor reverts with the "Invalid signer" message when
    ///         the zero address is supplied as the Relayer signer, preventing a permanently
    ///         broken deployment with an uncallable signer slot.
    function test_constructor_revertsOnZeroSigner() public {
        // require() with a string message reverts with abi-encoded Error(string).
        vm.expectRevert("Invalid signer");
        new VynxSettlement(address(0));
    }

    /// @notice Verifies that the constructor correctly persists the Relayer signer address in
    ///         the immutable `relayerSigner` slot and that `REFUND_TIMEOUT` equals 24 hours.
    function test_constructor_setsState() public view {
        assertEq(settlement.relayerSigner(), relayerSigner);
        assertEq(settlement.REFUND_TIMEOUT(), 24 hours);
    }

    // =========================================================================
    // lockIntent — revert paths
    // =========================================================================

    /// @notice Verifies that `lockIntent` reverts with `AmountMustBeGreaterThanZero` when
    ///         called with a zero token amount, preventing the creation of valueless dust escrows.
    function test_lockIntent_revertsWhenAmountIsZero() public {
        vm.prank(agent);
        vm.expectRevert(IVynxSettlement.AmountMustBeGreaterThanZero.selector);
        settlement.lockIntent(INTENT_ID, USDC, 0);
    }

    /// @notice Verifies that `lockIntent` reverts with `IntentAlreadyExists` on the second call
    ///         for the same `intentId`, ensuring each identifier maps to exactly one escrow.
    function test_lockIntent_revertsWhenIntentAlreadyExists() public {
        // First lock succeeds.
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        // The collision check fires before the token transfer, so no extra balance needed.
        vm.prank(agent);
        vm.expectRevert(IVynxSettlement.IntentAlreadyExists.selector);
        settlement.lockIntent(INTENT_ID, USDC, 1);
    }

    // =========================================================================
    // lockIntent — success paths
    // =========================================================================

    /// @notice Verifies that a successful `lockIntent` call writes all five escrow fields
    ///         correctly into storage and transfers the exact token amount into the contract.
    function test_lockIntent_success_storesEscrow() public {
        uint256 lockTimestamp = block.timestamp;

        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        (address _agent, address _token, uint256 _amount, uint256 _lockedAt, bool _isResolved) =
            settlement.escrows(INTENT_ID);

        assertEq(_agent, agent, "agent mismatch");
        assertEq(_token, USDC, "token mismatch");
        assertEq(_amount, DEFAULT_AMOUNT, "amount mismatch");
        assertEq(_lockedAt, lockTimestamp, "lockedAt mismatch");
        assertFalse(_isResolved, "should not be resolved after lock");

        // The contract must hold the deposited tokens.
        assertEq(IERC20(USDC).balanceOf(address(settlement)), DEFAULT_AMOUNT);
    }

    /// @notice Verifies that `lockIntent` emits an `IntentLocked` event with all four fields
    ///         (intentId, agent, token, amount) matching the supplied arguments exactly.
    function test_lockIntent_success_emitsEvent() public {
        // IntentLocked has three indexed params (intentId, agent, token) and one data param (amount).
        vm.expectEmit(true, true, true, true);
        emit IVynxSettlement.IntentLocked(INTENT_ID, agent, USDC, DEFAULT_AMOUNT);

        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);
    }

    // =========================================================================
    // claimFunds — revert paths
    // =========================================================================

    /// @notice Verifies that `claimFunds` reverts with `EscrowNotFound` when the supplied
    ///         `intentId` has never been registered, preventing claims against phantom escrows.
    function test_claimFunds_revertsWhenEscrowNotFound() public {
        // No lockIntent was called; the mapping slot is empty.
        bytes memory sig = _signClaim(RELAYER_PK, INTENT_ID, solver);
        vm.expectRevert(IVynxSettlement.EscrowNotFound.selector);
        settlement.claimFunds(INTENT_ID, solver, sig);
    }

    /// @notice Verifies that a second `claimFunds` call on an already-settled escrow reverts
    ///         with `EscrowAlreadyResolved`, enforcing the resolved-immutability invariant.
    function test_claimFunds_revertsWhenAlreadyResolved() public {
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        bytes memory sig = _signClaim(RELAYER_PK, INTENT_ID, solver);
        settlement.claimFunds(INTENT_ID, solver, sig);

        // Second claim on the same resolved escrow must revert.
        bytes memory sig2 = _signClaim(RELAYER_PK, INTENT_ID, solver);
        vm.expectRevert(IVynxSettlement.EscrowAlreadyResolved.selector);
        settlement.claimFunds(INTENT_ID, solver, sig2);
    }

    /// @notice Verifies that `claimFunds` reverts with `InvalidSignature` when the 65-byte
    ///         signature is signed by any key other than `relayerSigner`, blocking unauthorised claims.
    function test_claimFunds_revertsOnInvalidSignature() public {
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        // Sign with the WRONG private key — signature is structurally valid but the
        // recovered signer will not match relayerSigner.
        bytes memory badSig = _signClaim(WRONG_PK, INTENT_ID, solver);
        vm.expectRevert(IVynxSettlement.InvalidSignature.selector);
        settlement.claimFunds(INTENT_ID, solver, badSig);
    }

    // =========================================================================
    // claimFunds — success path
    // =========================================================================

    /// @notice Verifies that a valid `claimFunds` call transfers the full escrowed amount to
    ///         the solver, emits `FundsClaimed` with correct arguments, drains the contract,
    ///         and marks the escrow as resolved.
    function test_claimFunds_success_transfersTokensAndEmitsEvent() public {
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        bytes memory sig = _signClaim(RELAYER_PK, INTENT_ID, solver);

        // FundsClaimed has two indexed params (intentId, solver) and two data params (token, amount).
        vm.expectEmit(true, true, false, true);
        emit IVynxSettlement.FundsClaimed(INTENT_ID, solver, USDC, DEFAULT_AMOUNT);

        settlement.claimFunds(INTENT_ID, solver, sig);

        assertEq(IERC20(USDC).balanceOf(solver), DEFAULT_AMOUNT, "solver did not receive tokens");
        assertEq(IERC20(USDC).balanceOf(address(settlement)), 0, "contract should be drained");

        (,,,, bool _isResolved) = settlement.escrows(INTENT_ID);
        assertTrue(_isResolved, "escrow should be marked resolved");
    }

    // =========================================================================
    // refundIntent — revert paths
    // =========================================================================

    /// @notice Verifies that `refundIntent` reverts with `EscrowNotFound` when the supplied
    ///         `intentId` does not correspond to any registered escrow.
    function test_refundIntent_revertsWhenEscrowNotFound() public {
        vm.expectRevert(IVynxSettlement.EscrowNotFound.selector);
        settlement.refundIntent(INTENT_ID);
    }

    /// @notice Verifies that a second `refundIntent` call on an already-refunded escrow reverts
    ///         with `EscrowAlreadyResolved`, preventing double-refund exploitation.
    function test_refundIntent_revertsWhenAlreadyResolved() public {
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        (,,, uint256 lockedAt,) = settlement.escrows(INTENT_ID);
        vm.warp(lockedAt + settlement.REFUND_TIMEOUT() + 1);

        // First refund succeeds.
        settlement.refundIntent(INTENT_ID);

        // Second refund must fail because isResolved is now true.
        vm.expectRevert(IVynxSettlement.EscrowAlreadyResolved.selector);
        settlement.refundIntent(INTENT_ID);
    }

    /// @notice Verifies that `refundIntent` reverts with `RefundNotReadyYet` when called
    ///         one second before the 24-hour deadline, confirming the boundary condition is correct.
    function test_refundIntent_revertsBeforeTimeout() public {
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        (,,, uint256 lockedAt,) = settlement.escrows(INTENT_ID);
        // One second before the deadline — the contract's >= check means this must revert.
        vm.warp(lockedAt + settlement.REFUND_TIMEOUT() - 1);

        vm.expectRevert(IVynxSettlement.RefundNotReadyYet.selector);
        settlement.refundIntent(INTENT_ID);
    }

    // =========================================================================
    // refundIntent — success path
    // =========================================================================

    /// @notice Verifies that `refundIntent` succeeds at exactly `lockedAt + REFUND_TIMEOUT`
    ///         (the inclusive boundary), transfers tokens back to the agent, emits `IntentRefunded`,
    ///         drains the contract, and marks the escrow as resolved.
    function test_refundIntent_success_atExactBoundary() public {
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        (,,, uint256 lockedAt,) = settlement.escrows(INTENT_ID);

        // Warp to the exact expiry boundary. The contract uses >= so this must succeed.
        vm.warp(lockedAt + settlement.REFUND_TIMEOUT());

        // IntentRefunded has two indexed params (intentId, agent) and two data params (token, amount).
        vm.expectEmit(true, true, false, true);
        emit IVynxSettlement.IntentRefunded(INTENT_ID, agent, USDC, DEFAULT_AMOUNT);

        settlement.refundIntent(INTENT_ID);

        assertEq(IERC20(USDC).balanceOf(agent), DEFAULT_AMOUNT, "agent did not receive refund");
        assertEq(IERC20(USDC).balanceOf(address(settlement)), 0, "contract should be drained");

        (,,,, bool _isResolved) = settlement.escrows(INTENT_ID);
        assertTrue(_isResolved, "escrow should be marked resolved");
    }
}
