// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

interface IVault {
    function release(uint256 id) external returns (uint256);
}

/// @dev ERC-777-like token: on every transfer it calls back into the vault and tries to release again.
contract ReentrantToken is ERC20 {
    IVault public vault;
    uint256 public targetId;
    uint256 public reentryAttempts;
    uint256 public reentrySuccesses;

    constructor() ERC20("Hook", "HOOK") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function arm(address vault_, uint256 id) external {
        vault = IVault(vault_);
        targetId = id;
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (address(vault) != address(0) && from == address(vault) && reentryAttempts < 3) {
            reentryAttempts++;
            try vault.release(targetId) {
                reentrySuccesses++;
            } catch {}
        }
    }
}
