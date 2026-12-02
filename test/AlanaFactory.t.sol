// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AlanaFactory} from "../src/AlanaFactory.sol";
import {AlanaLock} from "../src/AlanaLock.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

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

    function _singleManager(address manager) internal pure returns (address[] memory) {
        address[] memory managers = new address[](1);
        managers[0] = manager;
        return managers;
    }

    function _createLock(
        string memory name,
        string memory symbol,
        uint256 keyPrice,
        uint256 expirationDuration,
        uint256 maxKeys,
        string memory baseTokenURI,
        address lockManager_,
        bool transferable,
        bool payInUsdc
    ) internal returns (address) {
        return factory.createLock(
            AlanaFactory.CreateLockParams({
                name: name,
                symbol: symbol,
                keyPrice: keyPrice,
                expirationDuration: expirationDuration,
                maxKeys: maxKeys,
                baseTokenURI: baseTokenURI,
                managers: _singleManager(lockManager_),
                transferable: transferable,
                payInUsdc: payInUsdc
            })
        );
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
        _createLock("Pass", "PASS", 1 ether, 30 days, 100, "ipfs://pass/", lockManager, false, false);
    }

    function test_AnyoneCanCreateALock() public {
        vm.prank(owner);
        factory.registerTemplate(address(template));

        vm.prank(stranger);
        address lock = _createLock("Pass", "PASS", 1 ether, 30 days, 100, "ipfs://pass/", lockManager, false, false);

        assertTrue(lock != address(0));
        assertEq(factory.implementationOf(lock), address(template));
        assertTrue(AlanaLock(lock).isLockManager(lockManager));
        assertEq(AlanaLock(lock).keyPrice(), 1 ether);
        assertEq(AlanaLock(lock).expirationDuration(), 30 days);
        assertEq(AlanaLock(lock).maxKeys(), 100);
    }

    function test_CreateLockRevertsWithNoManagers() public {
        vm.prank(owner);
        factory.registerTemplate(address(template));

        address[] memory empty = new address[](0);
        vm.expectRevert(AlanaFactory.NoManagers.selector);
        factory.createLock(
            AlanaFactory.CreateLockParams({
                name: "Pass",
                symbol: "PASS",
                keyPrice: 1 ether,
                expirationDuration: 30 days,
                maxKeys: 100,
                baseTokenURI: "ipfs://pass/",
                managers: empty,
                transferable: false,
                payInUsdc: false
            })
        );
    }

    function test_CreateLockWithMultipleManagers() public {
        vm.prank(owner);
        factory.registerTemplate(address(template));

        address managerA = makeAddr("managerA");
        address managerB = makeAddr("managerB");
        address[] memory managers = new address[](2);
        managers[0] = managerA;
        managers[1] = managerB;

        address lock = factory.createLock(
            AlanaFactory.CreateLockParams({
                name: "Pass",
                symbol: "PASS",
                keyPrice: 1 ether,
                expirationDuration: 30 days,
                maxKeys: 100,
                baseTokenURI: "ipfs://pass/",
                managers: managers,
                transferable: false,
                payInUsdc: false
            })
        );

        assertTrue(AlanaLock(lock).isLockManager(managerA));
        assertTrue(AlanaLock(lock).isLockManager(managerB));
        assertEq(AlanaLock(lock).getLockManagers().length, 2);
    }

    function test_EachLockIsAnIndependentClone() public {
        vm.startPrank(owner);
        factory.registerTemplate(address(template));
        vm.stopPrank();

        address lockA = _createLock("A", "A", 1 ether, 30 days, 10, "ipfs://a/", lockManager, false, false);
        address lockB = _createLock("B", "B", 2 ether, 60 days, 20, "ipfs://b/", lockManager, false, false);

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

    function test_OnlyOwnerCanSetUsdcToken() public {
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6, 0);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        factory.setUsdcToken(address(usdc));

        vm.prank(owner);
        factory.setUsdcToken(address(usdc));
        assertEq(factory.usdcToken(), address(usdc));
    }

    function test_SetUsdcTokenRevertsOnZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(AlanaFactory.ZeroAddress.selector);
        factory.setUsdcToken(address(0));
    }

    function test_CreateLockRevertsWhenUsdcRequestedButNotConfigured() public {
        vm.prank(owner);
        factory.registerTemplate(address(template));

        vm.expectRevert(AlanaFactory.UsdcNotConfigured.selector);
        _createLock("Pass", "PASS", 10e6, 30 days, 100, "ipfs://pass/", lockManager, false, true);
    }

    function test_CreateLockWithUsdcCapturesFactorysCurrentUsdcToken() public {
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6, 0);
        vm.startPrank(owner);
        factory.registerTemplate(address(template));
        factory.setUsdcToken(address(usdc));
        vm.stopPrank();

        address lock = _createLock("Pass", "PASS", 10e6, 30 days, 100, "ipfs://pass/", lockManager, false, true);
        assertEq(AlanaLock(lock).paymentToken(), address(usdc));

        // Changing the registered USDC token afterwards must not affect the already-created lock.
        MockERC20 otherUsdc = new MockERC20("Other USD Coin", "USDC2", 6, 0);
        vm.prank(owner);
        factory.setUsdcToken(address(otherUsdc));
        assertEq(AlanaLock(lock).paymentToken(), address(usdc));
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
