// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {VynxSettlement} from "../src/core/VynxSettlement.sol";

/// @title SettlementTestBase
/// @author VynX Protocol
/// @notice Abstract base contract shared by all VynxSettlement test suites.
///         Centralises fork setup, actor addresses, key constants, and ECDSA helpers
///         so that individual test files contain only assertions.
/// @dev All tests fork Base Mainnet and interact with the real USDC contract.
///      Token balances are seeded via Foundry's deal() cheat code.
abstract contract SettlementTestBase is Test {
    // =========================================================================
    // Token constants
    // =========================================================================

    /// @dev Native USDC on Base Mainnet (Circle's FiatToken v2.2 proxy).
    address internal constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;

    /// @dev Standard test amount: 1,000 USDC (6-decimal token).
    uint256 internal constant DEFAULT_AMOUNT = 1_000e6;

    // =========================================================================
    // Key pairs
    // =========================================================================

    /// @dev Anvil account #0 private key — used as the Relayer signing key in all tests.
    ///      This is a well-known test key. It must never hold real funds on any live network.
    uint256 internal constant RELAYER_PK = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    /// @dev Anvil account #1 private key — deliberately wrong key used in InvalidSignature tests.
    uint256 internal constant WRONG_PK = 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d;

    // =========================================================================
    // Default intent identifier
    // =========================================================================

    bytes32 internal constant INTENT_ID = keccak256("test-intent-1");

    // =========================================================================
    // Actors and contract under test
    // =========================================================================

    address internal relayerSigner;
    address internal agent;
    address internal solver;
    VynxSettlement internal settlement;

    // =========================================================================
    // Setup
    // =========================================================================

    /// @notice Forks Base Mainnet, deploys a fresh VynxSettlement instance, derives the
    ///         Relayer signer address from RELAYER_PK, and seeds the agent actor with
    ///         DEFAULT_AMOUNT USDC plus an unlimited ERC-20 approval for the settlement contract.
    /// @dev BASE_RPC_URL must be set in the environment (see .env.example); falls back to the
    ///      public Coinbase Base endpoint when the variable is absent.
    function setUp() public virtual {
        // Prefer an authenticated RPC from the environment for higher rate limits.
        // Falls back to the public Coinbase Base endpoint when BASE_RPC_URL is absent.
        string memory rpcUrl = vm.envOr("BASE_RPC_URL", string("https://mainnet.base.org"));
        vm.createSelectFork(rpcUrl);

        // Derive the Relayer address from the fixed test private key.
        relayerSigner = vm.addr(RELAYER_PK);

        // Create named actors with deterministic addresses.
        agent = makeAddr("agent");
        solver = makeAddr("solver");

        // Deploy the contract under test.
        settlement = new VynxSettlement(relayerSigner);

        // Seed the agent with USDC and grant the settlement contract unlimited allowance.
        // deal() writes directly to the USDC storage slot on the fork, bypassing supply checks.
        deal(USDC, agent, DEFAULT_AMOUNT);
        vm.prank(agent);
        IERC20(USDC).approve(address(settlement), type(uint256).max);
    }

    // =========================================================================
    // Helpers
    // =========================================================================

    /// @notice Builds a 65-byte ECDSA signature that VynxSettlement.claimFunds accepts.
    ///
    /// @dev The contract computes:
    ///        messageHash          = keccak256(abi.encodePacked(intentId, solver))
    ///        ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash)
    ///      and calls ECDSA.recover(ethSignedMessageHash, signature).
    ///
    ///      vm.sign(pk, digest) signs the digest as-is — no additional prefixing.
    ///      Therefore we must pass the already-prefixed ethSignedMessageHash to vm.sign.
    ///      Passing the raw messageHash instead would produce a signature that always fails.
    ///
    /// @param pk       Private key to sign with.
    /// @param intentId Intent identifier included in the signed payload.
    /// @param _solver  Solver address included in the signed payload.
    /// @return signature 65-byte signature packed as r || s || v.
    function _signClaim(uint256 pk, bytes32 intentId, address _solver) internal pure returns (bytes memory signature) {
        bytes32 messageHash = keccak256(abi.encodePacked(intentId, _solver));
        bytes32 ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, ethSignedMessageHash);
        signature = abi.encodePacked(r, s, v);
    }

    /// @notice Sets `_agent`'s USDC balance to `_amount` and approves the settlement contract.
    /// @dev Used in fuzz and multi-intent tests where the default setUp amount is insufficient.
    /// @param _agent  Address to fund.
    /// @param _amount Exact USDC amount to set (overwrites any existing balance).
    function _fundAndApprove(address _agent, uint256 _amount) internal {
        deal(USDC, _agent, _amount);
        vm.prank(_agent);
        IERC20(USDC).approve(address(settlement), type(uint256).max);
    }
}
