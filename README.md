# Token Vesting Vault

A multi-beneficiary ERC-20 vesting vault with cliff, linear unlock and owner revocation, built for token projects that need to distribute tokens to a team, investors and advisors over time instead of all at once.

[![CI](https://github.com/<your-username>/token-vesting-vault/actions/workflows/test.yml/badge.svg)](https://github.com/<your-username>/token-vesting-vault/actions)

## Overview

One `VestingVault` holds a single ERC-20 token. The owner (the project) funds the vault and creates vesting schedules for many beneficiaries. Beneficiaries claim tokens as they unlock, and the owner can revoke the **unvested** part of schedules marked as revocable (for example, when an employee leaves).

Key properties:

- **Cliff + linear vesting**, counted from `start` (the cliff does not shift the start of the linear formula).
- **Retroactive schedules**: `start` may be in the past.
- **Permissionless release**: anyone can trigger `release`, but tokens always go to the beneficiary.
- **Revocation freezes vesting**: the vested part stays claimable forever, the rest returns to the owner.
- **No over-promising**: a schedule can only be created if the vault holds enough tokens that are not yet promised to someone else.
- **Transferable schedules**: a beneficiary can move a schedule to a new wallet (the already released amount is preserved).

Built on OpenZeppelin v5 (`Ownable`, `SafeERC20`, `ReentrancyGuard`, `Math`), Solidity `^0.8.20`.

## How vesting works

Let `t` be the current time (`block.timestamp`), or `revokedAt` if the schedule was revoked.

```
t <  start + cliff     ->  vested = 0
t >= start + duration  ->  vested = total
otherwise              ->  vested = total * (t - start) / duration   (rounded down)
```

`duration` includes the cliff. `releasable = vested - released`.

### Example: 1,000,000 tokens, 12-month cliff, 48-month duration

(Months are shown as 30 days for readability.)

| Time since `start` | Vested | Share |
|---|---|---|
| Before start | 0 | 0 % |
| Month 6 (inside cliff) | 0 | 0 % |
| Month 11 | 0 | 0 % |
| **Month 12 (cliff ends)** | **250,000** | **25 %** |
| Month 24 | 500,000 | 50 % |
| Month 36 | 750,000 | 75 % |
| Month 48 and later | 1,000,000 | 100 % |

```
vested
1.0M |                                   ________________
     |                              ____/
0.75M|                         ____/
     |                    ____/
0.5M |               ____/
     |          ____/
0.25M|     ____/|
     |    |     (jump at cliff end)
   0 |____|_____|_____|_____|_____|_____|_____|____ time
     0   12    18    24    30    36    42    48  months
```

When the cliff ends, the part accrued up to that moment unlocks at once (25 % here), and vesting continues linearly.

### Rounding

Rounding is always down; the remainder is released at the end. For `total = 1000`, `cliff = 0`, `duration = 3`: after 1 s `vested = 333`, after 2 s `666`, after 3 s `1000`.

## Contract API

| Function | Who | Description |
|---|---|---|
| `createSchedule(beneficiary, amount, start, cliff, duration, revocable)` | owner | Creates a schedule backed by tokens already in the vault. Returns the id (starting from 1). |
| `revoke(id)` | owner | Returns the unvested part to the owner and freezes vesting. Allowed after full vesting (returns 0). |
| `withdrawUnallocated(to)` | owner | Sends out tokens that are not promised to any schedule (for example, sent by mistake). |
| `release(id)` | anyone | Pays all releasable tokens to the schedule's beneficiary. |
| `transferSchedule(id, newBeneficiary)` | beneficiary | Moves the schedule to a new address. |
| `vestedAmount(id)` / `releasable(id)` | view | Vested and currently claimable amounts. |
| `schedulesOf(beneficiary)` | view | Ids of all schedules of a beneficiary. |

Custom errors are used instead of revert strings (cheaper and easier to test).

### Typical flow

1. Deploy `VestingVault(token)`.
2. Transfer tokens to the vault address.
3. Owner calls `createSchedule(...)` for each beneficiary.
4. Beneficiaries (or anyone) call `release(id)` over time.
5. If needed, owner calls `revoke(id)` on a revocable schedule.

## Getting started

Requirements: [Foundry](https://book.getfoundry.sh/getting-started/installation).

```bash
git clone https://github.com/<your-username>/token-vesting-vault
cd token-vesting-vault
forge install OpenZeppelin/openzeppelin-contracts
forge build
```

Make sure `foundry.toml` contains the remapping:

```toml
remappings = ["@openzeppelin/contracts/=lib/openzeppelin-contracts/contracts/"]
```

## Running the tests

```bash
forge test -vv                      # all tests
forge test --fuzz-runs 10000        # heavier fuzzing
forge coverage                      # coverage report
forge snapshot                      # gas snapshot
```

The test suite covers:

- `vestedAmount` before start, inside the cliff, exactly at the cliff, in the middle, at the end and after the end
- repeated `release` calls: the sum of payouts equals `total` exactly
- `revoke` before the cliff, in the middle and after the end
- after `revoke`, the beneficiary can claim only what was vested at revocation time
- the vault cannot promise more than it holds
- access control: a stranger cannot create schedules, revoke, or release tokens "for themselves"
- reentrancy attack with a callback token
- `transferSchedule` and `schedulesOf` bookkeeping
- fuzz test: `vestedAmount` never exceeds `total` and never decreases over time

### Results

<!-- Paste the real output of `forge test` and `forge coverage` here. Example format: -->

```
Ran N tests: N passed, 0 failed

| File                | % Lines | % Statements | % Branches | % Funcs |
|---------------------|---------|--------------|------------|---------|
| src/VestingVault.sol| XX.XX%  | XX.XX%       | XX.XX%     | XX.XX%  |
```

## Security model

### Roles and permissions

| Role | Can | Cannot |
|---|---|---|
| **Owner** | fund the vault, create schedules, revoke revocable schedules (unvested part only), withdraw unallocated tokens | touch vested tokens, touch non-revocable schedules, withdraw tokens promised to schedules, change an existing schedule's terms |
| **Beneficiary** | release their vested tokens, transfer their schedule to another address | change terms, revoke, claim more than vested |
| **Anyone** | call `release(id)` | redirect payouts: tokens always go to the beneficiary |

### If the owner is malicious

A malicious owner can revoke any **revocable** schedule at any time and take back the part that has not vested yet. There is no notice period. Beneficiaries keep everything vested up to the revocation moment. Schedules created with `revocable = false` cannot be touched by the owner at all. Beneficiaries should check the `revocable` flag before relying on a schedule.

### If the owner key is stolen

The attacker gets the same powers as the owner:

- can revoke all revocable schedules and receive their unvested tokens
- can withdraw unallocated tokens
- can create schedules only up to the unallocated balance
- **cannot** take vested tokens or tokens of non-revocable schedules

There is no timelock, pause or multisig built in. In production, use a multisig (for example Safe) as the owner and consider `Ownable2Step`.

### Risks mitigated

| Risk | Mitigation |
|---|---|
| Reentrancy (callback tokens such as ERC-777) | Checks-Effects-Interactions order in `release` and `revoke` (state updated before transfer), plus `nonReentrant` |
| Overflow / precision loss | Solidity >= 0.8 checked arithmetic; multiplication before division via `Math.mulDiv` (no intermediate overflow) |
| Promising more than the vault holds | `createSchedule` requires `balance - totalAllocated >= amount`; `totalAllocated` is decreased on every payout and revocation |
| Taking promised tokens out | `withdrawUnallocated` only sends `balance - totalAllocated` |
| Paying the wrong address | `release` always sends to `schedule.beneficiary`, never to `msg.sender` |
| Vesting continuing after revoke | `revoked` and `revokedAt` freeze the formula |
| Unsafe ERC-20 transfers | `SafeERC20` |

### Risks NOT mitigated

- **Centralization**: a single owner key controls creation and revocation (see above).
- **Fee-on-transfer and rebasing tokens** are not supported: the vault may receive less than it accounts for.
- **Blacklisting tokens (for example USDC)**: if a beneficiary is blacklisted, `release` for that schedule reverts; the beneficiary can use `transferSchedule` to a clean address.
- **`renounceOwnership`** (inherited from `Ownable`) would leave unallocated tokens stuck forever and prevent new schedules and revocations.
- **Large numbers of schedules per beneficiary**: `transferSchedule` loops over the sender's schedule list, so an owner who creates thousands of schedules for one address can make that address's transfers expensive.
- **Not audited.** This is an educational / portfolio project.

## Known limitations

- Only one ERC-20 per vault; the token address is immutable.
- No support for fee-on-transfer, rebasing or otherwise non-standard ERC-20 tokens.
- Schedule terms cannot be changed after creation (revocation is the only owner action).
- `schedulesOf` order is not stable after `transferSchedule` (swap-and-pop removal).
- No pause, timelock or two-step ownership.

## How to verify

1. `forge test -vv` passes with no failures.
2. `forge coverage` shows the coverage numbers pasted above.
3. Mutation check: temporarily break the contract and confirm that tests fail, for example
   - swap `released += amount` and `safeTransfer` in `release`,
   - remove the `revoked ? revokedAt : block.timestamp` freeze,
   - replace `mulDiv(total, t - start, duration)` with `total / duration * (t - start)`.
4. Manually check the examples in this README against `vestedAmount` using `vm.warp`.

## License

MIT
