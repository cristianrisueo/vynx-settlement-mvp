// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import {SettlementTestBase} from "../SettlementTestBase.sol";
import {IVynxSettlement} from "../../src/interfaces/IVynxSettlement.sol";

/// @title FuzzTest
/// @author VynX Protocol
/// @notice Property-based fuzz tests that probe VynxSettlement with arbitrary inputs.
///         Three invariant-style properties are verified:
///         1. lockIntent stores state correctly for any valid (intentId, amount) pair.
///         2. Signatures from wrong keys ALWAYS produce InvalidSignature — 100% of the time.
///         3. Zero-amount lock ALWAYS reverts — regardless of intentId.
/// @dev Uses a Base Mainnet fork. No MockERC20.
contract FuzzTest is SettlementTestBase {
    // =========================================================================
    // Property 1: lockIntent storage correctness under arbitrary inputs
    // =========================================================================

    /// @notice For any non-zero amount and any intentId, a successful lock stores
    ///         the correct escrow fields in storage.
    /// @param intentId  Arbitrary 32-byte intent identifier.
    /// @param rawAmount Fuzzer-supplied amount, typed as uint96 to stay within safe
    ///                  USDC arithmetic bounds while still covering a wide value range.
    function testFuzz_lockIntent_arbitraryAmounts(bytes32 intentId, uint96 rawAmount) public {
        uint256 amount = uint256(rawAmount);
        vm.assume(amount > 0);

        // Override the agent's balance to match the fuzz amount and refresh approval.
        _fundAndApprove(agent, amount);

        uint256 lockTimestamp = block.timestamp;
        vm.prank(agent);
        settlement.lockIntent(intentId, USDC, amount);

        (address _agent, address _token, uint256 _amount, uint256 _lockedAt, bool _isResolved) =
            settlement.escrows(intentId);

        assertEq(_agent, agent, "escrow agent mismatch");
        assertEq(_token, USDC, "escrow token mismatch");
        assertEq(_amount, amount, "escrow amount mismatch");
        assertEq(_lockedAt, lockTimestamp, "escrow lockedAt mismatch");
        assertFalse(_isResolved, "newly created escrow must not be resolved");
    }

    // =========================================================================
    // Property 2: wrong signing key ALWAYS produces InvalidSignature
    // =========================================================================

    /// @notice No private key other than RELAYER_PK can produce a signature accepted
    ///         by claimFunds — regardless of what the fuzzer supplies.
    /// @param wrongPk Fuzz-supplied private key. Clamped to a valid secp256k1 scalar
    ///                via boundPrivateKey() before being passed to vm.sign(), which
    ///                would panic on an out-of-range value.
    function testFuzz_claimFunds_wrongKeyNeverClaims(uint256 wrongPk) public {
        // Clamp to a valid private key range [1, secp256k1 order - 1].
        wrongPk = boundPrivateKey(wrongPk);
        // Skip the one-in-2^256 collision where the fuzz value equals the real key.
        vm.assume(wrongPk != RELAYER_PK);

        // Lock an intent so claimFunds can reach the signature check.
        vm.prank(agent);
        settlement.lockIntent(INTENT_ID, USDC, DEFAULT_AMOUNT);

        // Build a structurally valid 65-byte signature signed with the wrong key.
        bytes memory badSig = _signClaim(wrongPk, INTENT_ID, solver);

        vm.expectRevert(IVynxSettlement.InvalidSignature.selector);
        settlement.claimFunds(INTENT_ID, solver, badSig);
    }

    // =========================================================================
    // Property 3: zero-amount lockIntent ALWAYS reverts
    // =========================================================================

    /// @notice lockIntent with amount == 0 must always revert with
    ///         AmountMustBeGreaterThanZero — regardless of the intentId supplied.
    /// @param intentId Arbitrary intent identifier; should have no effect on the revert.
    function testFuzz_lockIntent_zeroAmountAlwaysReverts(bytes32 intentId) public {
        vm.prank(agent);
        vm.expectRevert(IVynxSettlement.AmountMustBeGreaterThanZero.selector);
        settlement.lockIntent(intentId, USDC, 0);
    }
}
