# Read variables from .env without globally exporting them to every subprocess.
# Deploy targets pass PRIVATE_KEY, RELAYER_SIGNER, etc. explicitly.
# Tests rely on vm.envOr("BASE_RPC_URL", "https://mainnet.base.org") as the fallback
# so they work even when BASE_RPC_URL is not set in the shell environment.
#
# Environment variable convention:
#   BASE_RPC_URL         — Base Mainnet RPC endpoint
#   BASE_TESTNET_RPC_URL — Base Testnet (Sepolia) RPC endpoint
-include .env

.PHONY: build test test-invariants coverage slither deploy-anvil deploy-testnet deploy-mainnet

build:
	forge build

# Unit, integration, and fuzz tests only — invariant suite is excluded.
# vm.envOr("BASE_RPC_URL", "https://mainnet.base.org") provides the fallback fork URL.
test:
	forge test --no-match-path "test/invariant/*" -vvv

# Stateful invariant tests run via the offline Anvil script (rate-limit safe).
# Forks Base Mainnet via BASE_RPC_URL; falls back to the public endpoint if unset.
test-invariants:
	BASE_RPC_URL="$(if $(BASE_RPC_URL),$(BASE_RPC_URL),https://mainnet.base.org)" bash script/run_invariants_offline.sh

coverage:
	forge coverage --report lcov

# Static analysis — filters out third-party library warnings in lib/.
slither:
	slither . --filter-paths "lib"

# Deploy to a local Anvil node at http://localhost:8545 (no verification).
deploy-anvil:
	PRIVATE_KEY="$(PRIVATE_KEY)" \
	RELAYER_SIGNER="$(RELAYER_SIGNER)" \
	forge script script/DeployVynxSettlement.s.sol:DeployVynxSettlement \
		--rpc-url http://localhost:8545 \
		--broadcast \
		-vvvv

# Deploy to Base Testnet using BASE_TESTNET_RPC_URL and verify on Basescan.
deploy-testnet:
	PRIVATE_KEY="$(PRIVATE_KEY)" \
	RELAYER_SIGNER="$(RELAYER_SIGNER)" \
	ETHERSCAN_API_KEY="$(ETHERSCAN_API_KEY)" \
	forge script script/DeployVynxSettlement.s.sol:DeployVynxSettlement \
		--rpc-url "$(BASE_TESTNET_RPC_URL)" \
		--broadcast \
		--verify \
		-vvvv

# Deploy to Base Mainnet using BASE_RPC_URL and verify on Basescan.
deploy-mainnet:
	PRIVATE_KEY="$(PRIVATE_KEY)" \
	RELAYER_SIGNER="$(RELAYER_SIGNER)" \
	ETHERSCAN_API_KEY="$(ETHERSCAN_API_KEY)" \
	forge script script/DeployVynxSettlement.s.sol:DeployVynxSettlement \
		--rpc-url "$(BASE_RPC_URL)" \
		--broadcast \
		--verify \
		-vvvv
