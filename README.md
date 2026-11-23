# Token Vesting Vault

A single-token, multi-beneficiary vesting vault (cliff + linear unlock + owner revocation) for token projects that need to distribute team, investor and advisor allocations over time.

Built with [Foundry](https://book.getfoundry.sh/) and [OpenZeppelin Contracts v5](https://github.com/OpenZeppelin/openzeppelin-contracts) (`Ownable`, `SafeERC20`, `ReentrancyGuard`).

## How vesting works

```
t <  start + cliff       →  vested = 0
t >= start + duration    →  vested = total
otherwise                →  vested = total * (t - start) / duration   (rounded down)
```

The cliff does **not** shift the linear curve: time is measured from `start`, so when the cliff ends the amount accrued so far unlocks at once. For a revoked schedule `t` is frozen at `revokedAt`.

### Example: 1,000,000 tokens, 12-month cliff, 48 months total

| Month | Vested | Note |
|------:|-------:|------|
| 0 – 11 | 0 | cliff |
| 12 | 250,000 | cliff ends, 12/48 unlocks at once |
| 24 | 500,000 | linear |
| 36 | 750,000 | linear |
| 48+ | 1,000,000 | fully vested |

## API

| Function | Who | What |
|---|---|---|
| `createSchedule(beneficiary, amount, start, cliff, duration, revocable)` | owner | Creates a schedule backed by unallocated vault balance. `start` may be in the past. |
| `release(id)` | anyone | Sends `releasable(id)` to the **beneficiary** (not the caller). |
| `revoke(id)` | owner | Returns the unvested part to the owner and freezes vesting. Vested part stays claimable. |
| `withdrawUnallocated(to)` | owner | Recovers tokens not promised to any schedule. |
| `transferSchedule(id, newBeneficiary)` | beneficiary | Moves a schedule to a new wallet; released amount is preserved. |
| `vestedAmount(id)`, `releasable(id)`, `schedulesOf(addr)` | view | — |

## Running tests

```bash
git clone --recursive https://github.com/<you>/token-vesting-vault
cd token-vesting-vault
forge test
forge coverage --no-match-coverage "test|script" --ir-minimum
```

**Results:** 22 tests pass — 18 unit tests, 2 fuzz tests (1,000 runs each), 2 invariant tests (256 runs × 50 calls).

| File | Lines | Statements | Branches | Functions |
|---|---|---|---|---|
| `src/VestingVault.sol` | 100% | 98.97% | 94.44% | 100% |

What is covered:
- `vestedAmount` before start, inside the cliff, exactly at the cliff, mid-way, at the end and after the end; rounding down
- multiple `release` calls sum exactly to `total`
- `revoke` before the cliff, mid-way and after the end; after revoke only the vested part can be claimed, even 10 years later
- over-allocation is impossible
- access control for `createSchedule`, `revoke`, `withdrawUnallocated`, `transferSchedule`; `release` by a stranger pays the beneficiary
- re-entrancy through an ERC-777-style callback token
- fuzz: `vestedAmount <= total` and is non-decreasing in time; revoke splits `total` exactly between owner and beneficiary
- invariants over random create/release/revoke/withdraw/transfer/warp sequences: `balance >= totalAllocated` and `totalAllocated == Σ outstanding`

## Security model

**Roles**

- **Owner** (the project): creates schedules, revokes *revocable* schedules, withdraws unallocated tokens.
- **Beneficiary**: receives tokens and may move their schedule to another address.
- **Anyone**: may call `release`; tokens can only go to the beneficiary.

**If the owner is malicious or its key is stolen**, the attacker can:
- revoke every `revocable` schedule and take its *unvested* part;
- withdraw unallocated tokens;
- create new schedules from unallocated tokens.

The attacker **cannot** touch already vested tokens (they stay claimable after revoke), cannot take anything from non-revocable schedules, and cannot withdraw allocated tokens via `withdrawUnallocated`. Beneficiaries who need hard guarantees should require `revocable = false`. In production the owner should be a multisig / timelock.

**Risks addressed**

- **Re-entrancy:** `release` and `revoke` follow Checks → Effects → Interactions *and* use `nonReentrant`. Tested with a callback token.
- **Over-promising:** `createSchedule` requires `balance - totalAllocated >= amount`; an invariant test checks `balance >= totalAllocated` after any sequence of actions.
- **Overflow / precision:** Solidity 0.8 checked arithmetic; `Math.mulDiv` multiplies before dividing at full 512-bit precision, so `total * elapsed` never overflows and rounding is always down.
- **Revocation leakage:** vesting time is frozen at `revokedAt`.
- **Wrong recipient:** `release` always pays `schedule.beneficiary`.

**Not addressed / known limitations**

- **Fee-on-transfer and rebasing tokens are not supported.** Accounting assumes the vault receives and sends exact amounts; a negative rebase could leave `balance < totalAllocated`.
- **Owner centralization** for revocable schedules (see above); no timelock built in.
- A beneficiary who loses their key loses their tokens (`transferSchedule` requires the current key). A blacklisting token (e.g. USDC) could block payouts to a blacklisted beneficiary.
- `schedulesOf` is an unbounded array; a beneficiary with thousands of schedules makes `transferSchedule` expensive (only their own call is affected).
- Timestamps are `uint64` and rely on `block.timestamp` (validators can skew it by a few seconds).
- Custom errors are used instead of revert strings to save gas.

## Project layout

```
src/VestingVault.sol                 contract
test/VestingVault.t.sol              unit + fuzz tests
test/VestingVault.invariant.t.sol    invariant tests with a handler
test/mocks/                          MockERC20, ReentrantToken (ERC-777-style hook)
.github/workflows/test.yml           CI: fmt, build, test
```

## License

MIT
