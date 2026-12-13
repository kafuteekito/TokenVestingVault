// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {VestingVault} from "../src/VestingVault.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {ReentrantToken} from "./mocks/ReentrantToken.sol";

contract VestingVaultTest is Test {
    MockERC20 token;
    VestingVault vault;

    address owner = makeAddr("owner");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address mallory = makeAddr("mallory");

    uint64 constant START = 1_000_000;
    uint64 constant CLIFF = 200;
    uint64 constant DURATION = 1000;
    uint256 constant TOTAL = 1_000_000;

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

    function setUp() public {
        vm.warp(START - 100);
        token = new MockERC20();
        vm.prank(owner);
        vault = new VestingVault(IERC20(address(token)));
        token.mint(address(vault), 10 * TOTAL);
    }

    function _create(bool revocable) internal returns (uint256) {
        vm.prank(owner);
        return vault.createSchedule(alice, TOTAL, START, CLIFF, DURATION, revocable);
    }

    // ------------------------------------------------------------------
    // createSchedule
    // ------------------------------------------------------------------

    function test_Create_StoresScheduleAndEmits() public {
        vm.expectEmit(true, true, false, true);
        emit ScheduleCreated(1, alice, TOTAL, START, CLIFF, DURATION, true);
        uint256 id = _create(true);

        assertEq(id, 1);
        assertEq(vault.scheduleCount(), 1);
        assertEq(vault.totalAllocated(), TOTAL);
        uint256[] memory ids = vault.schedulesOf(alice);
        assertEq(ids.length, 1);
        assertEq(ids[0], 1);

        (address b, uint256 total, uint256 released,,,,, bool revocable, bool revoked) = vault.schedules(id);
        assertEq(b, alice);
        assertEq(total, TOTAL);
        assertEq(released, 0);
        assertTrue(revocable);
        assertFalse(revoked);

        assertEq(_create(false), 2);
    }

    function test_Create_RevertsOnBadParams() public {
        vm.startPrank(owner);
        vm.expectRevert(VestingVault.ZeroAddress.selector);
        vault.createSchedule(address(0), TOTAL, START, CLIFF, DURATION, true);
        vm.expectRevert(VestingVault.ZeroAmount.selector);
        vault.createSchedule(alice, 0, START, CLIFF, DURATION, true);
        vm.expectRevert(VestingVault.ZeroDuration.selector);
        vault.createSchedule(alice, TOTAL, START, 0, 0, true);
        vm.expectRevert(VestingVault.CliffExceedsDuration.selector);
        vault.createSchedule(alice, TOTAL, START, DURATION + 1, DURATION, true);
        // cliff == duration is allowed
        vault.createSchedule(alice, TOTAL, START, DURATION, DURATION, true);
        vm.stopPrank();
    }

    function test_Create_CannotOverpromise() public {
        vm.startPrank(owner);
        vault.createSchedule(alice, 6 * TOTAL, START, CLIFF, DURATION, true);
        vault.createSchedule(bob, 4 * TOTAL, START, CLIFF, DURATION, true); // exactly the balance
        vm.expectRevert(abi.encodeWithSelector(VestingVault.InsufficientUnallocated.selector, 0, 1));
        vault.createSchedule(bob, 1, START, CLIFF, DURATION, true);
        vm.stopPrank();
    }

    function test_Create_RetroactiveStartInPast() public {
        vm.warp(START + 500);
        vm.prank(owner);
        uint256 id = vault.createSchedule(alice, TOTAL, START, CLIFF, DURATION, false);
        assertEq(vault.vestedAmount(id), 500_000);
    }

    // ------------------------------------------------------------------
    // vestedAmount formula (table from the spec)
    // ------------------------------------------------------------------

    function test_Vested_SpecTable() public {
        uint256 id = _create(true);
        uint64[7] memory ts =
            [START - 10, START + 199, START + 200, START + 500, START + 777, START + 1000, START + 5000];
        uint256[7] memory expected = [uint256(0), 0, 200_000, 500_000, 777_000, 1_000_000, 1_000_000];
        for (uint256 i; i < ts.length; ++i) {
            vm.warp(ts[i]);
            assertEq(vault.vestedAmount(id), expected[i]);
            assertEq(vault.releasable(id), expected[i]);
        }
    }

    function test_Vested_RoundsDown() public {
        vm.prank(owner);
        uint256 id = vault.createSchedule(alice, 1000, START, 0, 3, false);
        vm.warp(START + 1);
        assertEq(vault.vestedAmount(id), 333);
        vm.warp(START + 2);
        assertEq(vault.vestedAmount(id), 666);
        vm.warp(START + 3);
        assertEq(vault.vestedAmount(id), 1000);
    }

    function test_Vested_UnknownIdReverts() public {
        vm.expectRevert(abi.encodeWithSelector(VestingVault.UnknownSchedule.selector, 42));
        vault.vestedAmount(42);
        vm.expectRevert(abi.encodeWithSelector(VestingVault.UnknownSchedule.selector, 0));
        vault.releasable(0);
    }

    // ------------------------------------------------------------------
    // release
    // ------------------------------------------------------------------

    function test_Release_MultipleTimesSumsToTotal() public {
        uint256 id = _create(true);
        uint64[5] memory ts = [START + 200, START + 333, START + 650, START + 999, START + 2000];
        uint256 sum;
        for (uint256 i; i < ts.length; ++i) {
            vm.warp(ts[i]);
            sum += vault.release(id);
        }
        assertEq(sum, TOTAL);
        assertEq(token.balanceOf(alice), TOTAL);
        assertEq(vault.totalAllocated(), 0);
        vm.expectRevert(VestingVault.NothingToRelease.selector);
        vault.release(id);
    }

    function test_Release_ByStrangerPaysBeneficiary() public {
        uint256 id = _create(true);
        vm.warp(START + 500);
        vm.expectEmit(true, true, false, true);
        emit Released(id, alice, 500_000);
        vm.prank(mallory);
        vault.release(id);
        assertEq(token.balanceOf(alice), 500_000);
        assertEq(token.balanceOf(mallory), 0);
    }

    function test_Release_RevertsInsideCliffAndUnknownId() public {
        uint256 id = _create(true);
        vm.warp(START + 199);
        vm.expectRevert(VestingVault.NothingToRelease.selector);
        vault.release(id);
        vm.expectRevert(abi.encodeWithSelector(VestingVault.UnknownSchedule.selector, 7));
        vault.release(7);
    }

    function test_Release_ReentrancyCannotDrain() public {
        ReentrantToken hook = new ReentrantToken();
        vm.prank(owner);
        VestingVault v = new VestingVault(IERC20(address(hook)));
        hook.mint(address(v), 2 * TOTAL);
        vm.startPrank(owner);
        uint256 id = v.createSchedule(alice, TOTAL, START, CLIFF, DURATION, true);
        v.createSchedule(bob, TOTAL, START, CLIFF, DURATION, true);
        vm.stopPrank();
        hook.arm(address(v), id);

        vm.warp(START + 500);
        v.release(id);

        assertGt(hook.reentryAttempts(), 0);
        assertEq(hook.reentrySuccesses(), 0);
        assertEq(hook.balanceOf(alice), 500_000);
        assertEq(v.totalAllocated(), 2 * TOTAL - 500_000);
    }

    // ------------------------------------------------------------------
    // revoke
    // ------------------------------------------------------------------

    function test_Revoke_BeforeCliffReturnsEverything() public {
        uint256 id = _create(true);
        vm.warp(START + 100);
        vm.expectEmit(true, false, false, true);
        emit Revoked(id, TOTAL);
        vm.prank(owner);
        assertEq(vault.revoke(id), TOTAL);
        assertEq(token.balanceOf(owner), TOTAL);
        assertEq(vault.totalAllocated(), 0);
        vm.warp(START + 10_000);
        assertEq(vault.vestedAmount(id), 0);
        vm.expectRevert(VestingVault.NothingToRelease.selector);
        vault.release(id);
    }

    function test_Revoke_MiddleFreezesVesting() public {
        uint256 id = _create(true);
        vm.warp(START + 300);
        vault.release(id); // alice takes 300k

        vm.warp(START + 600);
        vm.prank(owner);
        assertEq(vault.revoke(id), 400_000);
        assertEq(token.balanceOf(owner), 400_000);
        assertEq(vault.totalAllocated(), 300_000);

        // ten years later: still only what was vested at revocation
        vm.warp(START + 10 * 365 days);
        assertEq(vault.vestedAmount(id), 600_000);
        assertEq(vault.releasable(id), 300_000);
        vault.release(id);
        assertEq(token.balanceOf(alice), 600_000);
        assertEq(vault.totalAllocated(), 0);
        vm.expectRevert(VestingVault.NothingToRelease.selector);
        vault.release(id);
    }

    function test_Revoke_AfterEndReturnsZero() public {
        uint256 id = _create(true);
        vm.warp(START + DURATION + 1);
        vm.prank(owner);
        assertEq(vault.revoke(id), 0);
        assertEq(vault.releasable(id), TOTAL);
        vault.release(id);
        assertEq(token.balanceOf(alice), TOTAL);
    }

    function test_Revoke_RevertsIfNotRevocableOrTwice() public {
        uint256 fixedId = _create(false);
        uint256 id = _create(true);
        vm.startPrank(owner);
        vm.expectRevert(VestingVault.NotRevocable.selector);
        vault.revoke(fixedId);
        vault.revoke(id);
        vm.expectRevert(VestingVault.AlreadyRevoked.selector);
        vault.revoke(id);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // access control
    // ------------------------------------------------------------------

    function test_Access_OnlyOwner() public {
        uint256 id = _create(true);
        vm.startPrank(mallory);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, mallory));
        vault.createSchedule(mallory, 1, START, 0, 1, false);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, mallory));
        vault.revoke(id);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, mallory));
        vault.withdrawUnallocated(mallory);
        vm.expectRevert(VestingVault.NotBeneficiary.selector);
        vault.transferSchedule(id, mallory);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // withdrawUnallocated
    // ------------------------------------------------------------------

    function test_WithdrawUnallocated_LeavesPromisedTokens() public {
        _create(true);
        vm.startPrank(owner);
        assertEq(vault.withdrawUnallocated(bob), 9 * TOTAL);
        assertEq(token.balanceOf(bob), 9 * TOTAL);
        assertEq(token.balanceOf(address(vault)), TOTAL);
        vm.expectRevert(VestingVault.NothingToWithdraw.selector);
        vault.withdrawUnallocated(bob);
        vm.stopPrank();
    }

    function test_Constructor_RevertsOnZeroToken() public {
        vm.expectRevert(bytes("zero token"));
        new VestingVault(IERC20(address(0)));
    }

    // ------------------------------------------------------------------
    // transferSchedule (bonus)
    // ------------------------------------------------------------------

    function test_TransferSchedule_MovesOwnershipKeepsReleased() public {
        uint256 id1 = _create(true);
        uint256 id2 = _create(true);
        vm.warp(START + 400);
        vault.release(id1);

        vm.expectEmit(true, true, true, true);
        emit ScheduleTransferred(id1, alice, bob);
        vm.prank(alice);
        vault.transferSchedule(id1, bob);

        uint256[] memory a = vault.schedulesOf(alice);
        uint256[] memory b = vault.schedulesOf(bob);
        assertEq(a.length, 1);
        assertEq(a[0], id2);
        assertEq(b.length, 1);
        assertEq(b[0], id1);

        vm.warp(START + DURATION);
        vault.release(id1);
        assertEq(token.balanceOf(bob), 600_000);
        assertEq(token.balanceOf(alice), 400_000);

        vm.prank(bob);
        vm.expectRevert(VestingVault.ZeroAddress.selector);
        vault.transferSchedule(id1, address(0));
    }

    // ------------------------------------------------------------------
    // fuzz
    // ------------------------------------------------------------------

    function testFuzz_VestedBoundedAndMonotonic(uint256 amount, uint64 cliff, uint64 duration, uint64 t1, uint64 t2)
        public
    {
        amount = bound(amount, 1, type(uint128).max);
        duration = uint64(bound(duration, 1, 10 * 365 days));
        cliff = uint64(bound(cliff, 0, duration));
        t1 = uint64(bound(t1, 0, START + 2 * uint256(duration)));
        t2 = uint64(bound(t2, t1, START + 3 * uint256(duration)));

        token.mint(address(vault), amount);
        vm.prank(owner);
        uint256 id = vault.createSchedule(alice, amount, START, cliff, duration, true);

        vm.warp(t1);
        uint256 v1 = vault.vestedAmount(id);
        vm.warp(t2);
        uint256 v2 = vault.vestedAmount(id);

        assertLe(v1, amount);
        assertLe(v2, amount);
        assertLe(v1, v2);
        if (t2 >= START + duration) assertEq(v2, amount);
        if (t1 < START + cliff) assertEq(v1, 0);
    }

    function testFuzz_RevokeSplitsExactly(uint256 amount, uint64 revokeAt, uint64 later) public {
        amount = bound(amount, 1, type(uint128).max);
        revokeAt = uint64(bound(revokeAt, START - 100, START + 2 * DURATION));
        later = uint64(bound(later, revokeAt, START + 100 * DURATION));

        token.mint(address(vault), amount);
        vm.prank(owner);
        uint256 id = vault.createSchedule(bob, amount, START, CLIFF, DURATION, true);

        vm.warp(revokeAt);
        uint256 vestedAtRevoke = vault.vestedAmount(id);
        vm.prank(owner);
        uint256 returned = vault.revoke(id);

        vm.warp(later);
        assertEq(vault.vestedAmount(id), vestedAtRevoke);
        if (vestedAtRevoke > 0) vault.release(id);
        assertEq(token.balanceOf(bob) + returned, amount);
    }
}
