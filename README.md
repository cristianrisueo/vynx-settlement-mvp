# VynX Settlement MVP

A trust-minimised, single-contract escrow layer for high-frequency settlement on Base Mainnet.
Agents lock ERC-20 tokens on-chain; an off-chain Relayer co-signs disbursements via ECDSA; and
a hardcoded 24-hour timeout guarantees unconditional refunds.

---

## Quick Start

### Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation) >= 0.2
- `git` with submodule support

### Setup

```bash
# Clone the repository and initialise submodules
git clone https://github.com/vynx-protocol/vynx-settlement-mvp.git
cd vynx-settlement-mvp
git submodule update --init --recursive

# Copy the environment variable template
cp .env.example .env
# Edit .env and fill in BASE_RPC_URL (and optionally PRIVATE_KEY, RELAYER_SIGNER, ETHERSCAN_API_KEY)

# Run the standard test suite
make test
```

---

## Architecture Overview

VynX Settlement exposes three on-chain operations: `lockIntent` (Agent deposits tokens into escrow),
`claimFunds` (Solver withdraws with a Relayer ECDSA signature), and `refundIntent` (Agent reclaims
after the 24-hour timeout). There are no admin roles, no proxy, and no upgradability — one immutable
deployment per Relayer key.

For a full description of the component diagram, data flow, and key design decisions see
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Environment Variables

| Variable | Required | Description |
|---|---|---|
| `BASE_RPC_URL` | For tests and mainnet deploy | Base Mainnet RPC endpoint (e.g. Alchemy, Coinbase). Falls back to `https://mainnet.base.org` when absent. |
| `BASE_TESTNET_RPC_URL` | For testnet deploy | Base Sepolia RPC endpoint. |
| `PRIVATE_KEY` | For deploy | Hex private key of the deployer account. Must hold ETH for gas. Never commit this value. |
| `RELAYER_SIGNER` | For deploy | Address whose private key is held by the off-chain Relayer service. |
| `ETHERSCAN_API_KEY` | For deploy with verification | Basescan API key. Consumed by Foundry's `--verify` flag automatically. |

---

## Make Targets

| Target | Description |
|---|---|
| `make build` | Compile all contracts with `forge build`. |
| `make test` | Run unit, integration, and fuzz tests against a Base Mainnet fork. |
| `make test-invariants` | Run the stateful invariant suite via `script/run_invariants_offline.sh`. |
| `make coverage` | Generate an LCOV coverage report with `forge coverage`. |
| `make deploy-anvil` | Deploy to a local Anvil node at `http://localhost:8545` (no verification). |
| `make deploy-testnet` | Deploy to Base Sepolia and verify on Basescan. Requires `BASE_TESTNET_RPC_URL`, `PRIVATE_KEY`, `RELAYER_SIGNER`, `ETHERSCAN_API_KEY`. |
| `make deploy-mainnet` | Deploy to Base Mainnet and verify on Basescan. Requires `BASE_RPC_URL`, `PRIVATE_KEY`, `RELAYER_SIGNER`, `ETHERSCAN_API_KEY`. |
| `make slither` | Run Slither static analysis on `src/` (lib filtered). Zero actionable findings as of the last audit — see [docs/SECURITY.md §5](docs/SECURITY.md). |

---

## Documentation

| Document | Description |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | System overview, component diagram, data flow, and key design decisions |
| [docs/CONTRACTS.md](docs/CONTRACTS.md) | Full interface specification, struct definitions, event and error tables, and per-function parameter tables |
| [docs/FLOWS.md](docs/FLOWS.md) | Mermaid sequence diagrams for the happy path, refund path, multi-intent scenario, and ECDSA scheme |
| [docs/SECURITY.md](docs/SECURITY.md) | Threat model covering reentrancy, ECDSA replay, front-running, double-spend, and dust escrows |
| [docs/TESTS.md](docs/TESTS.md) | Test matrix (14 unit + 3 integration + 3 fuzz + 2 invariant), run commands, fuzz strategy, and coverage target |
| [LICENSE](LICENSE) | MIT License — Copyright (c) 2026 VynX Protocol |
