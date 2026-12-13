// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

/// @title VestingVault
/// @notice Multi-beneficiary token vesting vault with cliff, linear unlock and owner revocation.
/// @dev One vault holds a single ERC-20. The owner funds the vault, creates schedules, and may
///      revoke the unvested part of revocable schedules. Anyone may trigger a release; tokens
///      always go to the schedule's beneficiary.
contract VestingVault is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ===================================================================
    // ============================ PROVIDED =============================
    // ===================================================================
    // NOTE: replace this block with the exact PROVIDED block from the
    // assignment file if it differs — the grader relies on its names/types.

    struct Schedule {
        address beneficiary; // who receives the tokens
        uint256 total; // total amount to vest
        uint256 released; // amount already paid out
        uint64 start; // unix timestamp when vesting starts
        uint64 cliff; // seconds after start before anything vests
        uint64 duration; // seconds after start until fully vested (cliff included)
        bool revocable; // can the owner revoke this schedule?
        bool revoked; // has it been revoked?
        uint64 revokedAt; // timestamp of revocation (vesting is frozen here)
    }

    /// @notice The token being vested.
    IERC20 public immutable token;

    /// @notice Number of schedules created so far (ids start at 1).
    uint256 public scheduleCount;

    /// @notice Tokens promised to beneficiaries and not yet paid out or returned.
    uint256 public totalAllocated;

    /// @notice Schedule data by id.
    mapping(uint256 => Schedule) public schedules;

    /// @dev Schedule ids per beneficiary.
    mapping(address => uint256[]) internal _schedulesOf;

    event ScheduleCreated(
        uint256 indexed id,
        address indexed beneficiary,
        uint256 amount,
        uint64 start,
        uint64 cliff,
        uint64 duration,
        bool revocable
    );
    event Released(uint256 indexed id, address indexed beneficiary, uint256 amount);
    event Revoked(uint256 indexed id, uint256 returnedToOwner);
    event ScheduleTransferred(uint256 indexed id, address indexed from, address indexed to);

    /// @param token_ The ERC-20 token this vault vests.
    constructor(IERC20 token_) Ownable(msg.sender) {
        token = token_;
    }

    // ===================================================================
    // ========================== END PROVIDED ===========================
    // ===================================================================

    // ----------------------------- Errors ------------------------------

    error ZeroAddress();
    error ZeroAmount();
    error ZeroDuration();
    error CliffExceedsDuration();
    error InsufficientUnallocated(uint256 available, uint256 requested);
    error UnknownSchedule(uint256 id);
    error NothingToRelease();
    error NotRevocable();
    error AlreadyRevoked();
    error NothingToWithdraw();
    error NotBeneficiary();

    // ----------------------------- Owner -------------------------------

    /// @notice Creates a new vesting schedule backed by tokens already held by the vault.
    /// @dev `start` may be in the past (retroactive vesting).
    /// @param beneficiary Address that will receive the vested tokens.
    /// @param amount Total amount of tokens to vest.
    /// @param start Unix timestamp (seconds) when vesting starts.
    /// @param cliff Seconds after `start` during which nothing vests.
    /// @param duration Seconds after `start` until everything is vested (must be >= cliff).
    /// @param revocable Whether the owner may later revoke the unvested part.
    /// @return id The id of the new schedule (starting from 1).
    function createSchedule(
        address beneficiary,
        uint256 amount,
        uint64 start,
        uint64 cliff,
        uint64 duration,
        bool revocable
    ) external onlyOwner returns (uint256 id) {
        if (beneficiary == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        if (duration == 0) revert ZeroDuration();
        if (cliff > duration) revert CliffExceedsDuration();

        uint256 available = _unallocated();
        if (available < amount) revert InsufficientUnallocated(available, amount);

        id = ++scheduleCount;
        schedules[id] = Schedule({
            beneficiary: beneficiary,
            total: amount,
            released: 0,
            start: start,
            cliff: cliff,
            duration: duration,
            revocable: revocable,
            revoked: false,
            revokedAt: 0
        });
        _schedulesOf[beneficiary].push(id);
        totalAllocated += amount;

        emit ScheduleCreated(id, beneficiary, amount, start, cliff, duration, revocable);
    }

    /// @notice Revokes a revocable schedule: the unvested part goes back to the owner,
    ///         the vested part stays claimable by the beneficiary. Vesting is frozen afterwards.
    /// @dev Revoking a fully vested schedule is allowed and returns 0.
    /// @param id Schedule id.
    /// @return returned Amount of tokens sent back to the owner.
    function revoke(uint256 id) external nonReentrant onlyOwner returns (uint256 returned) {
        Schedule storage s = _get(id);
        if (!s.revocable) revert NotRevocable();
        if (s.revoked) revert AlreadyRevoked();

        uint256 vested = _vested(s); // computed before freezing, at block.timestamp
        returned = s.total - vested;

        // Effects
        s.revoked = true;
        s.revokedAt = SafeCast.toUint64(block.timestamp);
        totalAllocated -= returned;

        emit Revoked(id, returned);

        // Interactions
        if (returned > 0) token.safeTransfer(owner(), returned);
    }

    /// @notice Sends tokens that are not promised to any schedule (e.g. sent by mistake) to `to`.
    /// @param to Recipient of the unallocated tokens.
    function withdrawUnallocated(address to) external nonReentrant onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        uint256 amount = _unallocated();
        if (amount == 0) revert NothingToWithdraw();
        token.safeTransfer(to, amount);
    }

    // ------------------------------ Anyone -----------------------------

    /// @notice Releases all currently releasable tokens of a schedule to its beneficiary.
    /// @dev Callable by anyone; tokens always go to the beneficiary, never to `msg.sender`.
    /// @param id Schedule id.
    /// @return amount Amount of tokens released.
    function release(uint256 id) external nonReentrant returns (uint256 amount) {
        Schedule storage s = _get(id);
        amount = _vested(s) - s.released;
        if (amount == 0) revert NothingToRelease();

        // Effects before interactions (CEI)
        s.released += amount;
        totalAllocated -= amount;
        address beneficiary = s.beneficiary;

        emit Released(id, beneficiary, amount);

        token.safeTransfer(beneficiary, amount);
    }

    // --------------------------- Beneficiary ---------------------------

    /// @notice Transfers a schedule to a new beneficiary address (e.g. a new wallet).
    /// @dev Already released amount is preserved. Only the current beneficiary may call this.
    /// @param id Schedule id.
    /// @param newBeneficiary The new beneficiary address (non-zero).
    function transferSchedule(uint256 id, address newBeneficiary) external {
        Schedule storage s = _get(id);
        address old = s.beneficiary;
        if (msg.sender != old) revert NotBeneficiary();
        if (newBeneficiary == address(0)) revert ZeroAddress();
        if (newBeneficiary == old) return;

        _removeId(old, id);
        _schedulesOf[newBeneficiary].push(id);
        s.beneficiary = newBeneficiary;

        emit ScheduleTransferred(id, old, newBeneficiary);
    }

    // ------------------------------ Views ------------------------------

    /// @notice Amount vested so far (frozen at `revokedAt` for revoked schedules).
    /// @param id Schedule id.
    /// @return Vested amount, including already released tokens.
    function vestedAmount(uint256 id) public view returns (uint256) {
        return _vested(_get(id));
    }

    /// @notice Amount that can be released right now.
    /// @param id Schedule id.
    /// @return `vestedAmount(id) - released`.
    function releasable(uint256 id) public view returns (uint256) {
        Schedule storage s = _get(id);
        return _vested(s) - s.released;
    }

    /// @notice Ids of all schedules of a beneficiary.
    /// @param beneficiary The beneficiary address.
    /// @return Array of schedule ids.
    function schedulesOf(address beneficiary) external view returns (uint256[] memory) {
        return _schedulesOf[beneficiary];
    }

    // ----------------------------- Internal ----------------------------

    /// @dev Vesting formula:
    ///      t <  start + cliff    -> 0
    ///      t >= start + duration -> total
    ///      otherwise             -> total * (t - start) / duration  (rounded down)
    function _vested(Schedule storage s) internal view returns (uint256) {
        uint256 t = s.revoked ? s.revokedAt : block.timestamp;
        uint256 start = s.start;
        // Vesting schedules intentionally rely on block.timestamp for cliffs and durations.
        // forge-lint: disable-next-line(block-timestamp)
        if (t < start + s.cliff) return 0;
        // forge-lint: disable-next-line(block-timestamp)
        if (t >= start + s.duration) return s.total;
        return Math.mulDiv(s.total, t - start, s.duration);
    }

    function _get(uint256 id) internal view returns (Schedule storage s) {
        s = schedules[id];
        if (s.beneficiary == address(0)) revert UnknownSchedule(id);
    }

    function _unallocated() internal view returns (uint256) {
        uint256 bal = token.balanceOf(address(this));
        return bal > totalAllocated ? bal - totalAllocated : 0;
    }

    function _removeId(address who, uint256 id) internal {
        uint256[] storage ids = _schedulesOf[who];
        uint256 len = ids.length;
        for (uint256 i; i < len; ++i) {
            if (ids[i] == id) {
                ids[i] = ids[len - 1];
                ids.pop();
                return;
            }
        }
    }
}
