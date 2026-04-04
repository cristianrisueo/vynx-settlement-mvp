# Load environment variables from .env if present (contains BASE_RPC_URL, PRIVATE_KEY, etc.)
-include .env
export

.PHONY: build test coverage deploy

build:
	forge build

test:
	forge test -vvv

coverage:
	forge coverage --report lcov

deploy:
	forge script script/DeployVynxSettlement.s.sol:DeployVynxSettlement \
		--rpc-url $(BASE_RPC_URL) \
		--broadcast \
		--verify \
		-vvvv
