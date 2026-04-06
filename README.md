# VynX — Origin Lock

**The Headless Settlement Layer for the Machine-to-Machine Economy.**

VynX Origin Lock is a cryptographic primitive, not a product. It is the immutable on-chain enforcement layer that makes autonomous Agent-to-Agent (A2A) commerce possible at scale — a single-contract, zero-admin settlement engine deployed on Base L2, purpose-built for the **HFT Mindset** of agentic execution.

Capital enters the lock. It does not leave without a cryptographic key or the passage of exactly 24 hours. No exceptions. No governance. No upgrades. **This is the Trustless SLA.**

---

## The Problem: Settlement Risk in the M2M Economy

As autonomous agents begin to transact with one another at machine speed, legacy escrow designs fail catastrophically. They introduce:

- **Admin keys** — a single point of catastrophic failure and regulatory capture.
- **Proxy patterns** — upgradeable attack surfaces disguised as flexibility.
- **Optimistic settlement** — capital hostage risk without cryptographic guarantees.

The M2M economy demands infrastructure that matches its execution speed and removes all human-in-the-loop failure modes. That infrastructure is **Origin Lock**.

---

## The Architecture: Capital Hostage, Cryptographically Enforced

Origin Lock operates on a simple, unbreakable invariant: **locked capital cannot move without a Relayer signature or a 24-hour expiry**. There are no other paths. Ever.

The three primitives of the settlement state machine:

| Operation | Actor | Mechanism |
|---|---|---|
| `lockIntent` | Agent | Pulls ERC-20 capital into the Origin Lock vault. Capital is now **hostage**. |
| `claimFunds` | Solver | Releases capital to the designated Solver against a valid Relayer ECDSA co-signature. |
| `refundIntent` | Agent | Returns capital unconditionally after the 24-hour **Trustless SLA** window. |

Every transition is atomic, every state write precedes every token transfer (strict CEI + `ReentrancyGuard`), and the on-chain attack surface is deliberately kept at a **single, 300-line, audited contract**.

For the full system diagram, data flow, and design rationale, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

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
# Configure BASE_RPC_URL (and optionally PRIVATE_KEY, RELAYER_SIGNER, ETHERSCAN_API_KEY)

# Validate the full suite against a Base Mainnet fork
make test
```

---

## Environment Variables

| Variable | Required | Description |
|---|---|---|
| `BASE_RPC_URL` | For tests and mainnet deploy | Base Mainnet RPC endpoint (Alchemy, Coinbase CDP). Falls back to `https://mainnet.base.org` when absent. |
| `BASE_TESTNET_RPC_URL` | For testnet deploy | Base Sepolia RPC endpoint. |
| `PRIVATE_KEY` | For deploy | Hex private key of the deployer account. Must hold ETH for gas. Never commit this value. |
| `RELAYER_SIGNER` | For deploy | The address whose private key is held by the off-chain Relayer service. Embedded as `immutable` in the contract bytecode at construction — **cannot be rotated post-deploy**. |
| `ETHERSCAN_API_KEY` | For deploy with verification | Basescan API key. Consumed by Foundry's `--verify` flag. |

---

## Make Targets

| Target | Description |
|---|---|
| `make build` | Compile all contracts via `forge build`. |
| `make test` | Run the full suite (unit + integration + fuzz) against a live Base Mainnet fork. No mocks. |
| `make test-invariants` | Execute the stateful invariant campaign via `script/run_invariants_offline.sh`. Proves mathematical solvency. |
| `make coverage` | Generate LCOV coverage report. Target: **100%**. |
| `make deploy-anvil` | Deploy to a local Anvil node at `http://localhost:8545`. |
| `make deploy-testnet` | Deploy to Base Sepolia and verify on Basescan. |
| `make deploy-mainnet` | Deploy to Base Mainnet and verify on Basescan. Production path. |
| `make slither` | Run Slither static analysis. Zero actionable findings — see [docs/SECURITY.md §5](docs/SECURITY.md). |

---

## Documentation

| Document | Description |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | System overview, component diagram, data flow, and key design decisions |
| [docs/CONTRACTS.md](docs/CONTRACTS.md) | Full interface specification, struct definitions, event and error tables, and per-function parameter tables |
| [docs/FLOWS.md](docs/FLOWS.md) | Mermaid sequence diagrams for the happy path, refund path, multi-intent scenario, and ECDSA scheme |
| [docs/SECURITY.md](docs/SECURITY.md) | Threat model: reentrancy, ECDSA replay, front-running, double-spend, dust escrows |
| [docs/TESTS.md](docs/TESTS.md) | Test matrix (14 unit + 3 integration + 3 fuzz + 2 invariant), run commands, fuzz strategy, and coverage target |
| [LICENSE](LICENSE) | MIT License — Copyright (c) 2026 VynX Protocol |

---

## Security Posture

Origin Lock is engineered with a **zero-trust, minimal-surface** philosophy:

- **No admin key.** No owner. No pauser. No governance. Once deployed, the contract is immutable law.
- **No proxy.** No upgrade path. No delegatecall. The bytecode that is deployed is the bytecode that executes — forever.
- **No oracle dependency.** Settlement authorisation is a pure ECDSA operation over a deterministic payload. No external price feeds, no on-chain randomness.
- **OpenZeppelin v5 only.** All security-critical primitives (`ECDSA`, `MessageHashUtils`, `SafeERC20`, `ReentrancyGuard`) are sourced from the industry standard — vendored as a native git submodule.

**Gas target: < $0.01 per operation on Base L2.** Sub-cent execution economics enable the high-frequency throughput demanded by autonomous agent workflows.
