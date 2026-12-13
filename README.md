# Token Vesting Vault

A multi-beneficiary ERC-20 vesting vault with cliff, linear unlock and owner revocation, built for token projects that need to distribute tokens to a team, investors and advisors over time instead of all at once.

[![CI](https://github.com/kafuteekito/TokenVestingVault/actions/workflows/test.yml/badge.svg)](https://github.com/kafuteekito/TokenVestingVault/actions)

## Overview

One `VestingVault` holds a single ERC-20 token. The owner (the project) funds the vault and creates vesting schedules for many beneficiaries. Beneficiaries claim tokens as they unlock, and the owner can revoke the **unvested** part of schedules marked as revocable (for example, when an employee leaves).

Key properties:

- **Cliff + linear vesting**, counted from `start` (the cliff does not shift the start of the linear formula).
- **Retroactive schedules**: `start` may be in the past.
- **Permissionless release**: anyone can trigger `release`, but tokens always go to the beneficiary.
- **Revocation freezes vesting**: the vested part stays claimable forever, the rest returns to the owner.
- **No over-promising**: a schedule can only be created if the vault holds enough tokens that are not yet promised to someone else.
- **Transferable schedules**: a beneficiary can move a schedule to a new wallet (the already released amount is preserved).

Built with Foundry on OpenZeppelin v5 (`Ownable`, `SafeERC20`, `ReentrancyGuard`, `Math`, `SafeCast`). Pragma `^0.8.20`, compiled with solc `0.8.28`.

## Project structure

```
src/VestingVault.sol                 the vault contract
test/VestingVault.t.sol              unit and fuzz tests
test/VestingVault.invariant.t.sol    invariant tests (handler-based)
test/mocks/MockERC20.sol             mintable test token
test/mocks/ReentrantToken.sol        token with a transfer callback, used for the reentrancy test
script/Deploy.s.sol                  deploys a MockERC20 + vault and funds the vault
frontend/index.html                  single-file dApp for trying the vault on a local node
.github/workflows/test.yml           CI: fmt check, build, tests
```

## How vesting works

Let `t` be the current time (`block.timestamp`), or `revokedAt` if the schedule was revoked.

```
t <  start + cliff     ->  vested = 0
t >= start + duration  ->  vested = total
otherwise              ->  vested = total * (t - start) / duration   (rounded down)
```

`duration` includes the cliff, and `cliff <= duration` is enforced. `releasable = vested - released`.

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
 1.0M |                                    ●───────
      |                              ╱
0.75M |                        ●
      |                  ╱
 0.5M |            ●
      |      ╱
0.25M |     ●   <- jump at cliff end
      |     │
    0 |─────┘
      +-----+-----+-----+-----+-----+-----+-----+--> months
      0    12    18    24    30    36    42    48
```

When the cliff ends, the part accrued up to that moment unlocks at once (25 % here), and vesting continues linearly.

### Rounding

Rounding is always down; the remainder is released at the end. For `total = 1000`, `cliff = 0`, `duration = 3`: after 1 s `vested = 333`, after 2 s `666`, after 3 s `1000`.

## Contract API

| Function | Who | Description |
|---|---|---|
| `createSchedule(beneficiary, amount, start, cliff, duration, revocable)` | owner | Creates a schedule backed by tokens already in the vault. Returns the id (starting from 1). |
| `revoke(id)` | owner | Sends the unvested part to the owner and freezes vesting. Allowed after full vesting (returns 0). |
| `withdrawUnallocated(to)` | owner | Sends out tokens that are not promised to any schedule (for example, sent by mistake). |
| `release(id)` | anyone | Pays all releasable tokens to the schedule's beneficiary. |
| `transferSchedule(id, newBeneficiary)` | beneficiary | Moves the schedule to a new address. |
| `vestedAmount(id)` / `releasable(id)` | view | Vested and currently claimable amounts. |
| `schedulesOf(beneficiary)` | view | Ids of all schedules of a beneficiary. |
| `schedules(id)`, `scheduleCount`, `totalAllocated`, `token` | view | Public state. |

**Events:** `ScheduleCreated`, `Released`, `Revoked`, `ScheduleTransferred`.

**Custom errors** (cheaper than revert strings and easy to test; the only string revert is `"zero token"` in the constructor, which belongs to the provided starter code): `ZeroAddress`, `ZeroAmount`, `ZeroDuration`, `CliffExceedsDuration`, `InsufficientUnallocated(available, requested)`, `UnknownSchedule(id)`, `NothingToRelease`, `NotRevocable`, `AlreadyRevoked`, `NothingToWithdraw`, `NotBeneficiary`.

### Typical flow

1. Deploy `VestingVault(token)`. The deployer becomes the owner.
2. Transfer tokens to the vault address.
3. Owner calls `createSchedule(...)` for each beneficiary.
4. Beneficiaries (or anyone) call `release(id)` over time.
5. If needed, owner calls `revoke(id)` on a revocable schedule.

## Getting started

Requirements: [Foundry](https://book.getfoundry.sh/getting-started/installation).

```bash
git clone --recursive https://github.com/kafuteekito/TokenVestingVault
cd TokenVestingVault
forge build
```

`forge-std` and `openzeppelin-contracts` are git submodules in `lib/`. If you cloned without `--recursive`, run `git submodule update --init --recursive`. The `@openzeppelin/contracts/` remapping is already set in `foundry.toml`.

## Running the tests

```bash
forge test -vv                      # all tests
forge test --fuzz-runs 10000        # heavier fuzzing
forge coverage                      # coverage report
forge snapshot                      # gas snapshot
```

The test suite covers:

- `vestedAmount` before start, inside the cliff, exactly at the cliff, in the middle, at the end and after the end (the table above)
- rounding down
- repeated `release` calls: the sum of payouts equals `total` exactly
- `release` by a stranger still pays the beneficiary
- `revoke` before the cliff, in the middle and after the end; revoking twice or revoking a non-revocable schedule reverts
- after `revoke`, the beneficiary can claim only what was vested at revocation time
- the vault cannot promise more than it holds; retroactive schedules
- access control on all owner functions
- `withdrawUnallocated` never touches promised tokens
- reentrancy attack with a callback token (`ReentrantToken`)
- `transferSchedule` and `schedulesOf` bookkeeping
- fuzz: `vestedAmount` never exceeds `total` and never decreases over time
- fuzz: after revoke, vesting stays frozen and `returned to owner + paid to beneficiary == total` exactly
- invariants (random sequences of create / release / revoke / transfer / withdraw / time warps):
  - the vault balance always covers `totalAllocated`
  - `totalAllocated` always equals the sum of `total - released` over live schedules (unvested part removed on revoke)

### Results

Output of `forge test` and `forge coverage` (forge 1.10.1):

```
VestingVaultTest           21 passed, 0 failed   (unit + fuzz, 1000 fuzz runs)
VestingVaultInvariantTest   1 passed, 0 failed   (both invariants, 256 runs x 50 calls, 0 reverts)
Ran 2 test suites: 22 tests passed, 0 failed, 0 skipped (22 total tests)

| File                 | % Lines         | % Statements   | % Branches     | % Funcs         |
|----------------------|-----------------|----------------|----------------|-----------------|
| src/VestingVault.sol | 100.00% (77/77) | 98.97% (96/97) | 95.83% (23/24) | 100.00% (13/13) |
```

## Local deployment and frontend

1. Start a local node:

   ```bash
   anvil
   ```

2. Deploy a mock token and a vault funded with 1,000,000 tokens (use one of the private keys `anvil` prints; the deployer becomes the owner):

   ```bash
   forge script script/Deploy.s.sol --rpc-url http://127.0.0.1:8545 --broadcast --private-key <ANVIL_PRIVATE_KEY>
   ```

   The script prints the `Token` and `Vault` addresses.

3. Open `frontend/index.html` in a browser (it loads ethers v6 from a CDN, no build step). Choose **Local node** mode (uses anvil's unlocked accounts, no MetaMask needed) or **MetaMask**, connect, paste the vault address and click **Load vault**.

The dApp lets you:

- list the node's accounts, copy any address, switch which account you act as, or fill an address into the beneficiary / withdraw-to fields with one click (you can also paste a local test private key to act as that account)
- see the vault overview (owner, balance, allocated / unallocated, chain time) and your role
- fund the vault (mint the mock token or transfer from your account) and withdraw unallocated tokens
- create schedules with start offset / cliff / duration in days
- list schedules with vested / released / releasable amounts and call `release`, `revoke` and `transfer`
- move chain time forward (`evm_increaseTime` + `evm_mine`) to watch vesting progress
- run a self-check that creates one schedule per row of the table above, each for a different beneficiary with a role (team and advisors revocable, investors non-revocable), and compares `vestedAmount` with the table (must be run as the owner)
- give schedules optional labels such as "Seed investor" or "Team — CTO" (kept in the browser only; the contract has no labels)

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
| Reentrancy (callback tokens such as ERC-777) | Checks-Effects-Interactions order in `release` and `revoke` (state updated before transfer), plus `nonReentrant` on `release`, `revoke` and `withdrawUnallocated` |
| Overflow / precision loss | Solidity >= 0.8 checked arithmetic; `Math.mulDiv` for `total * elapsed / duration` (full precision, no intermediate overflow); `SafeCast` for `revokedAt` |
| Promising more than the vault holds | `createSchedule` requires `balance - totalAllocated >= amount`; `totalAllocated` is decreased on every payout and revocation |
| Taking promised tokens out | `withdrawUnallocated` only sends `balance - totalAllocated` |
| Paying the wrong address | `release` always sends to `schedule.beneficiary`, never to `msg.sender` |
| Vesting continuing after revoke | `revoked` and `revokedAt` freeze the formula |
| Unsafe ERC-20 transfers | `SafeERC20` |

### Risks NOT mitigated

- **Centralization**: a single owner key controls creation and revocation (see above).
- **Fee-on-transfer and rebasing tokens** are not supported: the vault may receive less than it accounts for.
- **Blacklisting tokens (for example USDC)**: if a beneficiary is blacklisted, `release` for that schedule reverts; the beneficiary can use `transferSchedule` to a clean address. If the owner is blacklisted, `revoke` reverts.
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
2. `forge coverage` shows the numbers in [Results](#results).
3. Mutation check: temporarily break the contract and confirm that tests fail, for example
   - remove the `revoked ? revokedAt : block.timestamp` freeze in `_vested`,
   - replace `Math.mulDiv(s.total, t - start, s.duration)` with `s.total / s.duration * (t - start)`,
   - remove `nonReentrant` from `release` **and** move `s.released += amount` after `safeTransfer` (with only one of the two changes the attack is still blocked).
4. Check the table in this README against `vestedAmount`, either with `vm.warp` in a test or with the self-check button in the frontend.

## License

MIT
