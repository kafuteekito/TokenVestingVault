// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {VestingVault} from "../src/VestingVault.sol";
import {MockERC20} from "../test/mocks/MockERC20.sol";

/// @notice Local deployment helper: deploys a mock token and the vault, and funds the vault.
contract Deploy is Script {
    function run() external {
        vm.startBroadcast();
        MockERC20 token = new MockERC20();
        VestingVault vault = new VestingVault(token);
        token.mint(address(vault), 1_000_000 ether);
        vm.stopBroadcast();

        console.log("Token:", address(token));
        console.log("Vault:", address(vault));
    }
}
