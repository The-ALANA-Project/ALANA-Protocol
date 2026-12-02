// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {AlanaFactory} from "../src/AlanaFactory.sol";
import {AlanaLock} from "../src/AlanaLock.sol";
import {MockERC20} from "../test/mocks/MockERC20.sol";

/// @notice Deploys AlanaFactory + the AlanaLock template, registers the template (and a USDC
///         token if applicable), and writes deployments/<chainId>.json for the frontend to read.
/// @dev Required env vars: PRIVATE_KEY (deployer), ALANA_OWNER (factory owner — the deploy
///      refuses to proceed if the deployed factory's owner ends up different from this address).
///      Optional: USDC_ADDRESS on non-local chains — NOT guessed or hardcoded here; if you want
///      USDC-denominated locks available on a real network, verify the canonical USDC address
///      for that chain yourself and pass it explicitly. On chain 31337 (local Anvil) a MockERC20
///      stand-in is deployed automatically instead.
///
///      If the deployer is not the same address as ALANA_OWNER (the recommended setup for real
///      deployments — "a fresh deployer wallet holding no other privileges"), this script cannot
///      call the owner-only setup functions itself. It deploys the factory/template/mock-USDC
///      and prints the exact `cast send` commands the real owner must run afterward.
contract Deploy is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        address expectedOwner = vm.envAddress("ALANA_OWNER");
        bool deployerIsOwner = deployer == expectedOwner;

        vm.startBroadcast(deployerKey);

        AlanaFactory factory = new AlanaFactory(expectedOwner);
        AlanaLock template = new AlanaLock();

        address usdc;
        if (block.chainid == 31337) {
            usdc = address(new MockERC20("USD Coin (mock)", "USDC", 6, 1_000_000e6));
        } else {
            usdc = vm.envOr("USDC_ADDRESS", address(0));
        }

        if (deployerIsOwner) {
            factory.registerTemplate(address(template));
            if (usdc != address(0)) {
                factory.setUsdcToken(usdc);
            }
        }

        vm.stopBroadcast();

        require(factory.owner() == expectedOwner, "deployed factory owner does not match ALANA_OWNER");

        console.log("AlanaFactory:  ", address(factory));
        console.log("AlanaLock template:", address(template));
        console.log("USDC token:    ", usdc);
        console.log("Owner:         ", factory.owner());

        if (!deployerIsOwner) {
            console.log("");
            console.log("Deployer is not the owner - the owner must separately run:");
            console.log(
                string.concat(
                    "  cast send ",
                    vm.toString(address(factory)),
                    ' "registerTemplate(address)" ',
                    vm.toString(address(template)),
                    " --private-key <OWNER_KEY> --rpc-url <RPC>"
                )
            );
            if (usdc != address(0)) {
                console.log(
                    string.concat(
                        "  cast send ",
                        vm.toString(address(factory)),
                        ' "setUsdcToken(address)" ',
                        vm.toString(usdc),
                        " --private-key <OWNER_KEY> --rpc-url <RPC>"
                    )
                );
            }
        }

        string memory json = string.concat(
            "{\n",
            '  "chainId": ',
            vm.toString(block.chainid),
            ",\n",
            '  "factory": "',
            vm.toString(address(factory)),
            '",\n',
            '  "template": "',
            vm.toString(address(template)),
            '",\n',
            '  "usdc": "',
            vm.toString(usdc),
            '",\n',
            '  "owner": "',
            vm.toString(factory.owner()),
            '"\n',
            "}\n"
        );
        string memory path = string.concat("deployments/", vm.toString(block.chainid), ".json");
        vm.writeFile(path, json);
        console.log("Wrote", path);
    }
}
