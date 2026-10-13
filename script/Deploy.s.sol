// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.37;

import {Script, console} from "forge-std/Script.sol";
import {TaggrToken} from "../src/TaggrToken.sol";

/// @notice Deploys TaggrToken with the canister EOA as minter and controller.
/// @dev Configure `.env` first (`cp .env.example .env`):
///      PRIVATE_KEY (funded deployer), MAINNET_RPC_URL, ETHERSCAN_API_KEY,
///      TAGGR_MINTER, TAGGR_CONTROLLER. Then run:
///        forge script script/Deploy.s.sol --rpc-url mainnet --broadcast --verify
///      The signer is read from the environment rather than `--private-key` so
///      the key never appears in the shell history or the process list.
contract Deploy is Script {
    error ZeroRoleAddress(string role);
    error RoleMismatch(string role);

    function run() external {
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        address minter = vm.envAddress("TAGGR_MINTER");
        address controller = vm.envAddress("TAGGR_CONTROLLER");

        if (minter == address(0)) revert ZeroRoleAddress("TAGGR_MINTER");
        if (controller == address(0)) revert ZeroRoleAddress("TAGGR_CONTROLLER");

        address deployer = vm.addr(privateKey);
        console.log("chain id:", block.chainid);
        console.log("deployer:", deployer);
        console.log("deployer balance (wei):", deployer.balance);

        vm.startBroadcast(privateKey);
        TaggrToken token = new TaggrToken(minter, controller);
        vm.stopBroadcast();

        if (token.minter() != minter) revert RoleMismatch("minter");
        if (token.controller() != controller) revert RoleMismatch("controller");

        console.log("TaggrToken deployed at:", address(token));
        console.log("minter:", minter);
        console.log("controller:", controller);
    }
}
