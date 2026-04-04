// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {VynxSettlement} from "../../src/core/VynxSettlement.sol";
import {Handler} from "./Handler.sol";

/// @title InvariantTest
/// @author VynX Protocol
/// @notice Stateful invariant suite for VynxSettlement.
///         The fuzzer drives the Handler's three action functions and after every sequence
///         verifies two global properties that must hold unconditionally:
///
///         1. Absolute Solvency — the contract's USDC balance is always ≥ the sum of all
///            unresolved escrow amounts.  A shortfall would mean funds were lost or stolen.
///
///         2. Resolved Immutability — once an escrow's isResolved flag is set to true it
///            can never revert to false.  A violation would allow double-claims or double-refunds.
///
/// @dev Forks Base Mainnet for the real USDC token.  Handler ghost variables mirror on-chain
///      state so that the invariant assertions remain O(1) for the solvency check.
contract InvariantTest is Test {
    // =========================================================================
    // Constants
    // =========================================================================

    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    /// @dev Anvil account #0 key — matches the key used to build the handler's Relayer signer.
    uint256 internal constant RELAYER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    // =========================================================================
    // State
    // =========================================================================

    VynxSettlement internal settlement;
    Handler internal handler;

    // =========================================================================
    // Setup
    // =========================================================================

    function setUp() public {
        string memory rpcUrl = vm.envOr("BASE_RPC_URL", string("https://mainnet.base.org"));
        vm.createSelectFork(rpcUrl);

        // Mark USDC as persistent so Foundry's invariant runner can access it across
        // any internal fork switches it performs between invariant function evaluations.
        vm.makePersistent(USDC);

        address relayerSigner = vm.addr(RELAYER_PK);
        address agent = makeAddr("agent");
        address solver = makeAddr("solver");

        settlement = new VynxSettlement(relayerSigner);
        handler = new Handler(settlement, agent, solver);

        vm.makePersistent(address(settlement));
        vm.makePersistent(address(handler));

        // Restrict the fuzzer to only call handler functions, keeping the action
        // space bounded to the three meaningful state transitions.
        targetContract(address(handler));
    }

    // =========================================================================
    // Invariant 1: Absolute Solvency
    // =========================================================================

    /// @notice The USDC balance held by VynxSettlement must always be greater than or
    ///         equal to the sum of all unresolved escrow amounts tracked by the handler.
    ///
    ///         A shortfall would indicate that tokens were transferred out without a
    ///         corresponding escrow resolution — impossible under correct CEI + ReentrancyGuard,
    ///         but this invariant provides a machine-checked proof.
    function invariant_solvency() public view {
        assertGe(
            IERC20(USDC).balanceOf(address(settlement)),
            handler.ghost_totalLocked(),
            "solvency violated: contract balance < total unresolved escrow amounts"
        );
    }

    // =========================================================================
    // Invariant 2: Resolved Immutability
    // =========================================================================

    /// @notice Once an escrow is marked resolved it must remain resolved forever.
    ///         Iterates only the set of intentIds the handler has already confirmed
    ///         as resolved to keep the loop bounded.
    ///
    ///         A violation here would mean that storage was overwritten after resolution,
    ///         opening a double-spend attack vector.
    function invariant_resolvedIsImmutable() public view {
        uint256 len = handler.resolvedIntentIdsLength();
        for (uint256 i = 0; i < len; i++) {
            bytes32 intentId = handler.resolvedIntentIds(i);
            (,,,, bool isResolved) = settlement.escrows(intentId);
            assertTrue(isResolved, "immutability violated: resolved escrow became unresolved");
        }
    }
}
