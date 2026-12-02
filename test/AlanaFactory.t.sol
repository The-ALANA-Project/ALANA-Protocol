// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AlanaFactory} from "../src/AlanaFactory.sol";
import {AlanaLock} from "../src/AlanaLock.sol";

contract AlanaFactoryTest is Test {
    AlanaFactory internal factory;
    AlanaLock internal template;

    address internal owner = makeAddr("owner");
    address internal stranger = makeAddr("stranger");
    address internal lockManager = makeAddr("lockManager");

    function setUp() public {
        factory = new AlanaFactory(owner);
        template = new AlanaLock();
    }

    function test_OwnerIsSetAtDeployment() public view {
        assertEq(factory.owner(), owner);
    }

    function test_OnlyOwnerCanRegisterTemplate() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        factory.registerTemplate(address(template));

        vm.prank(owner);
        factory.registerTemplate(address(template));
        assertEq(factory.currentTemplate(), address(template));
    }

    function test_RegisterTemplateRevertsOnZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(AlanaFactory.ZeroAddress.selector);
        factory.registerTemplate(address(0));
    }

    function test_CreateLockRevertsWithoutTemplate() public {
        vm.expectRevert(AlanaFactory.NoTemplateRegistered.selector);
        factory.createLock("Pass", "PASS", 1 ether, 30 days, 100, "ipfs://pass/", lockManager, false);
    }

    function test_AnyoneCanCreateALock() public {
        vm.prank(owner);
        factory.registerTemplate(address(template));

        vm.prank(stranger);
        address lock = factory.createLock("Pass", "PASS", 1 ether, 30 days, 100, "ipfs://pass/", lockManager, false);

        assertTrue(lock != address(0));
        assertEq(factory.implementationOf(lock), address(template));
        assertEq(AlanaLock(lock).lockManager(), lockManager);
        assertEq(AlanaLock(lock).keyPrice(), 1 ether);
        assertEq(AlanaLock(lock).expirationDuration(), 30 days);
        assertEq(AlanaLock(lock).maxKeys(), 100);
    }

    function test_EachLockIsAnIndependentClone() public {
        vm.startPrank(owner);
        factory.registerTemplate(address(template));
        vm.stopPrank();

        address lockA = factory.createLock("A", "A", 1 ether, 30 days, 10, "ipfs://a/", lockManager, false);
        address lockB = factory.createLock("B", "B", 2 ether, 60 days, 20, "ipfs://b/", lockManager, false);

        assertTrue(lockA != lockB);
        assertEq(AlanaLock(lockA).keyPrice(), 1 ether);
        assertEq(AlanaLock(lockB).keyPrice(), 2 ether);
    }

    /// @dev Ownable2Step: a transfer must be accepted by the pending owner before it takes effect.
    function test_TwoStepOwnershipTransfer() public {
        address safe = makeAddr("safe");

        vm.prank(owner);
        factory.transferOwnership(safe);

        // Not yet transferred: old owner still owns the factory.
        assertEq(factory.owner(), owner);
        assertEq(factory.pendingOwner(), safe);

        vm.prank(safe);
        factory.acceptOwnership();

        assertEq(factory.owner(), safe);
    }

    /// @dev Structural guard for design decision: the factory must never expose any fee lever.
    function test_FactoryHasNoFeeFunction() public {
        bytes4[3] memory feeSelectors = [
            bytes4(keccak256("setProtocolFee(uint256)")),
            bytes4(keccak256("protocolFee()")),
            bytes4(keccak256("withdraw(address)"))
        ];
        for (uint256 i = 0; i < feeSelectors.length; i++) {
            (bool success,) = address(factory).call(abi.encodePacked(feeSelectors[i]));
            assertFalse(success, "factory must not expose fee/withdraw selectors");
        }
    }
}
