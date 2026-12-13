// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {VestingVault} from "../src/VestingVault.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

/// @dev Drives random sequences of create / release / revoke / withdraw / transfer / warp.
contract Handler is Test {
    VestingVault public vault;
    MockERC20 public token;
    address public owner;
    address[] public actors;

    constructor(VestingVault vault_, MockERC20 token_, address owner_) {
        vault = vault_;
        token = token_;
        owner = owner_;
        actors.push(makeAddr("a1"));
        actors.push(makeAddr("a2"));
        actors.push(makeAddr("a3"));
    }

    function fund(uint256 amount) external {
        token.mint(address(vault), bound(amount, 0, 1e30));
    }

    function create(uint256 actor, uint256 amount, uint64 startOffset, uint64 cliff, uint64 duration, bool rev)
        external
    {
        amount = bound(amount, 1, 1e30);
        duration = uint64(bound(duration, 1, 1000 days));
        cliff = uint64(bound(cliff, 0, duration));
        uint64 start = uint64(block.timestamp) - 100 days + uint64(bound(startOffset, 0, 200 days));
        vm.prank(owner);
        try vault.createSchedule(actors[actor % actors.length], amount, start, cliff, duration, rev) {} catch {}
    }

    function release(uint256 id) external {
        uint256 n = vault.scheduleCount();
        if (n == 0) return;
        try vault.release(bound(id, 1, n)) {} catch {}
    }

    function revoke(uint256 id) external {
        uint256 n = vault.scheduleCount();
        if (n == 0) return;
        vm.prank(owner);
        try vault.revoke(bound(id, 1, n)) {} catch {}
    }

    function withdraw() external {
        vm.prank(owner);
        try vault.withdrawUnallocated(owner) {} catch {}
    }

    function transfer(uint256 id, uint256 to) external {
        uint256 n = vault.scheduleCount();
        if (n == 0) return;
        id = bound(id, 1, n);
        (address b,,,,,,,,) = vault.schedules(id);
        vm.prank(b);
        try vault.transferSchedule(id, actors[to % actors.length]) {} catch {}
    }

    function warp(uint256 dt) external {
        vm.warp(block.timestamp + bound(dt, 0, 100 days));
    }
}

contract VestingVaultInvariantTest is Test {
    VestingVault vault;
    MockERC20 token;
    Handler handler;
    address owner = makeAddr("owner");

    function setUp() public {
        vm.warp(365 days);
        token = new MockERC20();
        vm.prank(owner);
        vault = new VestingVault(IERC20(address(token)));
        handler = new Handler(vault, token, owner);
        targetContract(address(handler));
    }

    /// Vault always holds at least what it promised.
    function invariant_BalanceCoversAllocation() public view {
        assertGe(token.balanceOf(address(vault)), vault.totalAllocated());
    }

    /// totalAllocated equals the sum of outstanding (unreleased, not-returned) amounts.
    function invariant_AllocationAccounting() public view {
        uint256 sum;
        uint256 n = vault.scheduleCount();
        for (uint256 id = 1; id <= n; ++id) {
            (, uint256 total, uint256 released,,,,,, bool revoked) = vault.schedules(id);
            uint256 cap = revoked ? vault.vestedAmount(id) : total;
            assertLe(released, cap);
            sum += cap - released;
        }
        assertEq(sum, vault.totalAllocated());
    }
}
