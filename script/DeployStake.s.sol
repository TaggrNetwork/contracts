// SPDX-License-Identifier: GPL-3.0-only
pragma solidity 0.8.37;

import {Script, console} from "forge-std/Script.sol";
import {TaggrToken} from "../src/TaggrToken.sol";
import {TaggrStake} from "../src/TaggrStake.sol";

/// @notice Deploys TaggrStake for the deployed TaggrToken.
/// @dev Needs PRIVATE_KEY (funded deployer, holds no role), MAINNET_RPC_URL,
///      ETHERSCAN_API_KEY and TAGGR_TOKEN in `.env`. Then run:
///        forge script script/DeployStake.s.sol --rpc-url mainnet --broadcast --verify
///      Deploying grants the contract nothing: it only becomes controller once
///      the current controller nominates it and `acceptTokenController()` runs.
contract DeployStake is Script {
    error NotAContract(address token);
    error NotTaggrToken(address token);
    error DeploymentMismatch();

    function run() external {
        uint256 privateKey = vm.envUint("PRIVATE_KEY");
        TaggrToken token = TaggrToken(vm.envAddress("TAGGR_TOKEN"));

        if (address(token).code.length == 0) revert NotAContract(address(token));
        if (token.MAX_SUPPLY() != 1_000_000e18) revert NotTaggrToken(address(token));

        address deployer = vm.addr(privateKey);
        console.log("chain id:", block.chainid);
        console.log("deployer:", deployer);
        console.log("deployer balance (wei):", deployer.balance);
        console.log("token:", address(token));
        console.log("token controller:", token.controller());

        vm.startBroadcast(privateKey);
        TaggrStake st = new TaggrStake(token);
        vm.stopBroadcast();

        if (address(st.token()) != address(token) || st.wasController() || st.epoch() != 0) {
            revert DeploymentMismatch();
        }

        console.log("TaggrStake deployed at:", address(st));
    }
}
