// SPDX-License-Identifier: MIT
pragma solidity 0.8.33;

import {Script} from "forge-std/Script.sol";
import {VynxSettlement} from "../src/core/VynxSettlement.sol";

/// @title DeployVynxSettlement
/// @author VynX Protocol
/// @notice Forge deployment script for VynxSettlement on Base Mainnet.
///         Reads the deployer key and Relayer signer address from environment variables
///         so that no secrets are ever embedded in source code.
///
/// @dev Run via Makefile:
///        make deploy
///      which executes:
///        forge script script/DeployVynxSettlement.s.sol:DeployVynxSettlement \
///          --rpc-url $BASE_RPC_URL --broadcast --verify -vvvv
///
///      Required environment variables (set in .env, never committed):
///        PRIVATE_KEY       — hex private key of the deployer account (must hold ETH for gas)
///        RELAYER_SIGNER    — address whose private key is held by the off-chain Relayer service
///        BASE_RPC_URL      — Base Mainnet RPC endpoint; consumed by the Makefile --rpc-url flag
///        ETHERSCAN_API_KEY — Basescan API key; consumed by Foundry's --verify flag automatically
contract DeployVynxSettlement is Script {
    /// @notice Reads deployment parameters from environment variables, broadcasts a single
    ///         `VynxSettlement` deployment transaction signed by `PRIVATE_KEY`, and returns
    ///         the newly deployed contract address for use by the Forge broadcast artefacts.
    /// @return settlement The deployed `VynxSettlement` contract instance.
    function run() external returns (VynxSettlement settlement) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address relayerSigner = vm.envAddress("RELAYER_SIGNER");

        vm.startBroadcast(deployerKey);
        settlement = new VynxSettlement(relayerSigner);
        vm.stopBroadcast();
    }
}
