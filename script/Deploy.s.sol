// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script} from "forge-std/Script.sol";
import {console} from "forge-std/console.sol";
import {AlanaFactory} from "../src/AlanaFactory.sol";
import {AlanaLock} from "../src/AlanaLock.sol";

/// @notice Deploys AlanaFactory + the AlanaLock template, registers the template, and writes
///         deployments/<chainId>.json for the frontend to read.
/// @dev Required env vars: PRIVATE_KEY (deployer), ALANA_OWNER (factory owner — the deploy
///      refuses to proceed if the deployed factory's owner ends up different from this address).
contract Deploy is Script {
    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address expectedOwner = vm.envAddress("ALANA_OWNER");

        vm.startBroadcast(deployerKey);

        AlanaFactory factory = new AlanaFactory(expectedOwner);
        AlanaLock template = new AlanaLock();
        factory.registerTemplate(address(template));

        vm.stopBroadcast();

        require(factory.owner() == expectedOwner, "deployed factory owner does not match ALANA_OWNER");

        console.log("AlanaFactory:", address(factory));
        console.log("AlanaLock template:", address(template));
        console.log("Owner:", factory.owner());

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
