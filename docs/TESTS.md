# VynX Settlement — Test Suite Documentation

## 1. Overview

The test suite achieves **100% branch and line coverage** of `VynxSettlement.sol` across four
complementary test categories: unit, integration, fuzz, and stateful invariant. All tests fork
Base Mainnet and interact with the production USDC contract via Foundry's `deal()` cheat code.
No `MockERC20` is used anywhere in the codebase.

---

## 2. Test Matrix

### 2.1. Unit Tests — `test/unit/VynxSettlement.t.sol`

| Test Function | Category | What It Verifies |
|---|---|---|
| `test_constructor_revertsOnZeroSigner` | Revert | Constructor reverts with `"Invalid signer"` when `address(0)` is supplied as the Relayer signer |
| `test_constructor_setsState` | Success | `relayerSigner` is stored correctly and `REFUND_TIMEOUT` equals `24 hours` |
| `test_lockIntent_revertsWhenAmountIsZero` | Revert | `lockIntent` reverts with `AmountMustBeGreaterThanZero` when `amount == 0` |
| `test_lockIntent_revertsWhenIntentAlreadyExists` | Revert | `lockIntent` reverts with `IntentAlreadyExists` on a duplicate `intentId` |
| `test_lockIntent_success_storesEscrow` | Success | All five `Escrow` fields are written correctly and tokens are transferred to the contract |
| `test_lockIntent_success_emitsEvent` | Success | `IntentLocked` is emitted with all four arguments matching the call parameters |
| `test_claimFunds_revertsWhenEscrowNotFound` | Revert | `claimFunds` reverts with `EscrowNotFound` for an unregistered `intentId` |
| `test_claimFunds_revertsWhenAlreadyResolved` | Revert | `claimFunds` reverts with `EscrowAlreadyResolved` on a second claim attempt |
| `test_claimFunds_revertsOnInvalidSignature` | Revert | `claimFunds` reverts with `InvalidSignature` when signed with a key other than `relayerSigner` |
| `test_claimFunds_success_transfersTokensAndEmitsEvent` | Success | Full token transfer to solver, `FundsClaimed` event emission, and `isResolved = true` |
| `test_refundIntent_revertsWhenEscrowNotFound` | Revert | `refundIntent` reverts with `EscrowNotFound` for an unregistered `intentId` |
| `test_refundIntent_revertsWhenAlreadyResolved` | Revert | `refundIntent` reverts with `EscrowAlreadyResolved` after a successful first refund |
| `test_refundIntent_revertsBeforeTimeout` | Revert | `refundIntent` reverts with `RefundNotReadyYet` one second before the 24-hour deadline |
| `test_refundIntent_success_atExactBoundary` | Success | Refund succeeds at exactly `lockedAt + REFUND_TIMEOUT`; tokens returned to agent, `isResolved = true` |

**Total unit tests: 14**

### 2.2. Integration Tests — `test/integration/FullFlow.t.sol`

| Test Function | Scenario |
|---|---|
| `test_fullHappyPath_lockClaimSolver` | Complete lock → Relayer signs → solver claims lifecycle on a single intent |
| `test_fullRefundPath_lockWarpRefund` | Complete lock → 24-hour warp → agent refund lifecycle on a single intent |
| `test_multiIntent_claimOneRefundOther` | Two concurrent intents: first claimed by solver, second refunded to agent; contract fully drained |

**Total integration tests: 3**

### 2.3. Fuzz Tests — `test/fuzz/Fuzz.t.sol`

| Test Function | Property Verified |
|---|---|
| `testFuzz_lockIntent_arbitraryAmounts(bytes32, uint96)` | For any non-zero `amount` and any `intentId`, `lockIntent` stores all five escrow fields correctly |
| `testFuzz_claimFunds_wrongKeyNeverClaims(uint256)` | For every valid secp256k1 private key other than `RELAYER_PK`, `claimFunds` always reverts with `InvalidSignature` |
| `testFuzz_lockIntent_zeroAmountAlwaysReverts(bytes32)` | For any `intentId`, a zero-amount `lockIntent` always reverts with `AmountMustBeGreaterThanZero` |

**Total fuzz tests: 3**

**Fuzz parameters:**
- `rawAmount` is typed as `uint96` to remain within safe USDC arithmetic bounds while covering
  a wide value range (0 to approximately 7.9 × 10²⁸).
- `wrongPk` is clamped via `boundPrivateKey()` to the valid secp256k1 scalar range `[1, n-1]`
  before being passed to `vm.sign()`, which would panic on out-of-range values.
- `vm.assume(wrongPk != RELAYER_PK)` discards the negligible probability of a collision.

### 2.4. Invariant Tests — `test/invariant/Invariants.t.sol`

| Invariant Function | Property |
|---|---|
| `invariant_solvency` | The contract's USDC balance is always greater than or equal to the sum of all unresolved escrow amounts (`ghost_totalLocked`) |
| `invariant_resolvedIsImmutable` | Every `intentId` recorded as resolved in the handler's ghost set has `isResolved == true` in contract storage — permanently |

**Total invariant tests: 2**

---

## 3. Run Commands

### Standard Test Suite (unit + integration + fuzz)

```bash
make test
# Equivalent: forge test --no-match-path "test/invariant/*" -vvv
```

### Invariant / Stateful Fuzzing Suite

```bash
make test-invariants
# Equivalent: bash script/run_invariants_offline.sh
```

The invariant script spins up an ephemeral Anvil instance, forks Base Mainnet, and runs
Foundry's stateful fuzzer against the `Handler` contract. See
`script/run_invariants_offline.sh` for the exact `forge test` flags (depth, runs, seed).

### Coverage Report

```bash
make coverage
# Equivalent: forge coverage --report lcov
```

Coverage output is written to `lcov.info`. Use `genhtml` or any LCOV-compatible tool to
render a human-readable HTML report.

---

## 4. Test Infrastructure

### 4.1. Base Class — `SettlementTestBase`

All concrete test contracts inherit from `SettlementTestBase`, which provides:

- Base Mainnet fork creation via `vm.createSelectFork(BASE_RPC_URL)`.
- A deterministic `relayerSigner` address derived from Anvil account #0 (`RELAYER_PK`).
- Named actor addresses (`agent`, `solver`) via `makeAddr()`.
- A freshly deployed `VynxSettlement` instance per test.
- USDC balance seeding via `deal(USDC, agent, DEFAULT_AMOUNT)` with unlimited approval.
- `_signClaim(pk, intentId, solver)` helper that constructs the exact 65-byte signature
  format accepted by `claimFunds`.
- `_fundAndApprove(agent, amount)` helper for fuzz and multi-intent tests.

### 4.2. Invariant Handler — `Handler`

`Handler` wraps the three state-changing functions with ghost-variable bookkeeping:

- `ghost_totalLocked` — running sum of all amounts in unresolved escrows.
- `lockedIntentIds[]` — ordered list of all locked intent identifiers.
- `resolvedIntentIds[]` — ordered list of all resolved intent identifiers.

The fuzzer is restricted to target only the handler (`targetContract(address(handler))`),
bounding the action space to the three meaningful state transitions and preventing the
fuzzer from generating nonsensical call sequences.

### 4.3. Fork Strategy

All tests use `vm.createSelectFork` with `BASE_RPC_URL` (or the public fallback endpoint
`https://mainnet.base.org`). Token balances are overwritten via `deal()`, which directly
writes to the USDC proxy storage, bypassing supply checks. This approach tests the contract
against the exact token ABI and storage layout it will encounter in production.

---

## 5. Coverage Target

| Metric | Target |
|---|---|
| Line coverage | 100% |
| Branch coverage | 100% |
| Function coverage | 100% |
| Statement coverage | 100% |

Every revert path, every success path, and every boundary condition in `VynxSettlement.sol`
is exercised by at least one dedicated test function. The fuzz and invariant suites provide
additional confidence that these properties hold across an unbounded input space.
