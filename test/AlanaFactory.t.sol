// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AlanaFactory} from "../src/AlanaFactory.sol";
import {AlanaLock} from "../src/AlanaLock.sol";
import {AlanaLockPro} from "../src/AlanaLockPro.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract AlanaFactoryTest is Test {
    AlanaFactory internal factory;
    AlanaLock internal liteTemplate;
    AlanaLockPro internal proTemplate;

    address internal owner = makeAddr("owner");
    address internal stranger = makeAddr("stranger");
    address internal lockManager = makeAddr("lockManager");

    function setUp() public {
        factory = new AlanaFactory(owner);
        liteTemplate = new AlanaLock();
        proTemplate = new AlanaLockPro();
    }

    function _singleManager(address manager) internal pure returns (address[] memory) {
        address[] memory managers = new address[](1);
        managers[0] = manager;
        return managers;
    }

    function _createLiteLock(
        string memory name,
        string memory symbol,
        uint256 keyPrice,
        uint256 expirationDuration,
        uint256 maxKeys,
        string memory baseTokenURI,
        address lockManager_,
        bool transferable,
        address paymentToken
    ) internal returns (address) {
        return factory.createLiteLock(
            AlanaFactory.CreateLiteLockParams({
                name: name,
                symbol: symbol,
                keyPrice: keyPrice,
                expirationDuration: expirationDuration,
                maxKeys: maxKeys,
                baseTokenURI: baseTokenURI,
                managers: _singleManager(lockManager_),
                transferable: transferable,
                paymentToken: paymentToken,
                burnReducesSupply: false
            })
        );
    }

    function _createProLock(
        string memory name,
        string memory symbol,
        uint256 keyPrice,
        uint256 maxKeys,
        uint256 maxKeysPerAddress,
        address lockManager_,
        address paymentToken
    ) internal returns (address) {
        return factory.createProLock(
            AlanaFactory.CreateProLockParams({
                name: name,
                symbol: symbol,
                keyPrice: keyPrice,
                expirationDuration: 30 days,
                maxKeys: maxKeys,
                maxKeysPerAddress: maxKeysPerAddress,
                baseTokenURI: "ipfs://pro/",
                managers: _singleManager(lockManager_),
                transferable: false,
                paymentToken: paymentToken,
                burnReducesSupply: false
            })
        );
    }

    function test_OwnerIsSetAtDeployment() public view {
        assertEq(factory.owner(), owner);
    }

    // ---- Template registration ----

    function test_OnlyOwnerCanRegisterLiteTemplate() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        factory.registerLiteTemplate(address(liteTemplate));

        vm.prank(owner);
        factory.registerLiteTemplate(address(liteTemplate));
        assertEq(factory.liteTemplate(), address(liteTemplate));
    }

    function test_OnlyOwnerCanRegisterProTemplate() public {
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        factory.registerProTemplate(address(proTemplate));

        vm.prank(owner);
        factory.registerProTemplate(address(proTemplate));
        assertEq(factory.proTemplate(), address(proTemplate));
    }

    function test_RegisterTemplateRevertsOnZeroAddress() public {
        vm.startPrank(owner);
        vm.expectRevert(AlanaFactory.ZeroAddress.selector);
        factory.registerLiteTemplate(address(0));

        vm.expectRevert(AlanaFactory.ZeroAddress.selector);
        factory.registerProTemplate(address(0));
        vm.stopPrank();
    }

    function test_CreateLiteLockRevertsWithoutTemplate() public {
        vm.expectRevert(AlanaFactory.NoTemplateRegistered.selector);
        _createLiteLock("Pass", "PASS", 1 ether, 30 days, 100, "ipfs://pass/", lockManager, false, address(0));
    }

    function test_CreateProLockRevertsWithoutTemplate() public {
        vm.expectRevert(AlanaFactory.NoTemplateRegistered.selector);
        _createProLock("Pass", "PASS", 1 ether, 100, 3, lockManager, address(0));
    }

    /// @dev Registering a Pro template must not make Lite lock creation start using it, and
    ///      vice versa — the two tiers are independent slots.
    function test_TemplatesAreIndependentPerTier() public {
        vm.prank(owner);
        factory.registerProTemplate(address(proTemplate));

        vm.expectRevert(AlanaFactory.NoTemplateRegistered.selector);
        _createLiteLock("Pass", "PASS", 1 ether, 30 days, 100, "ipfs://pass/", lockManager, false, address(0));
    }

    // ---- Lite lock creation ----

    function test_AnyoneCanCreateALiteLock() public {
        vm.prank(owner);
        factory.registerLiteTemplate(address(liteTemplate));

        vm.prank(stranger);
        address lock =
            _createLiteLock("Pass", "PASS", 1 ether, 30 days, 100, "ipfs://pass/", lockManager, false, address(0));

        assertTrue(lock != address(0));
        assertEq(factory.implementationOf(lock), address(liteTemplate));
        assertTrue(AlanaLock(lock).isLockManager(lockManager));
        assertEq(AlanaLock(lock).keyPrice(), 1 ether);
        assertEq(AlanaLock(lock).expirationDuration(), 30 days);
        assertEq(AlanaLock(lock).maxKeys(), 100);
    }

    function test_CreateLiteLockRevertsWithNoManagers() public {
        vm.prank(owner);
        factory.registerLiteTemplate(address(liteTemplate));

        address[] memory empty = new address[](0);
        vm.expectRevert(AlanaFactory.NoManagers.selector);
        factory.createLiteLock(
            AlanaFactory.CreateLiteLockParams({
                name: "Pass",
                symbol: "PASS",
                keyPrice: 1 ether,
                expirationDuration: 30 days,
                maxKeys: 100,
                baseTokenURI: "ipfs://pass/",
                managers: empty,
                transferable: false,
                paymentToken: address(0),
                burnReducesSupply: false
            })
        );
    }

    function test_CreateLiteLockWithMultipleManagers() public {
        vm.prank(owner);
        factory.registerLiteTemplate(address(liteTemplate));

        address managerA = makeAddr("managerA");
        address managerB = makeAddr("managerB");
        address[] memory managers = new address[](2);
        managers[0] = managerA;
        managers[1] = managerB;

        address lock = factory.createLiteLock(
            AlanaFactory.CreateLiteLockParams({
                name: "Pass",
                symbol: "PASS",
                keyPrice: 1 ether,
                expirationDuration: 30 days,
                maxKeys: 100,
                baseTokenURI: "ipfs://pass/",
                managers: managers,
                transferable: false,
                paymentToken: address(0),
                burnReducesSupply: false
            })
        );

        assertTrue(AlanaLock(lock).isLockManager(managerA));
        assertTrue(AlanaLock(lock).isLockManager(managerB));
        assertEq(AlanaLock(lock).getLockManagers().length, 2);
    }

    function test_EachLiteLockIsAnIndependentClone() public {
        vm.prank(owner);
        factory.registerLiteTemplate(address(liteTemplate));

        address lockA =
            _createLiteLock("A", "A", 1 ether, 30 days, 10, "ipfs://a/", lockManager, false, address(0));
        address lockB =
            _createLiteLock("B", "B", 2 ether, 60 days, 20, "ipfs://b/", lockManager, false, address(0));

        assertTrue(lockA != lockB);
        assertEq(AlanaLock(lockA).keyPrice(), 1 ether);
        assertEq(AlanaLock(lockB).keyPrice(), 2 ether);
    }

    // ---- Pro lock creation ----

    function test_AnyoneCanCreateAProLock() public {
        vm.prank(owner);
        factory.registerProTemplate(address(proTemplate));

        vm.prank(stranger);
        address lock = _createProLock("Pro Pass", "PRO", 1 ether, 100, 3, lockManager, address(0));

        assertTrue(lock != address(0));
        assertEq(factory.implementationOf(lock), address(proTemplate));
        assertTrue(AlanaLockPro(lock).isLockManager(lockManager));
        assertEq(AlanaLockPro(lock).maxKeysPerAddress(), 3);
    }

    function test_CreateProLockRevertsWithNoManagers() public {
        vm.prank(owner);
        factory.registerProTemplate(address(proTemplate));

        address[] memory empty = new address[](0);
        vm.expectRevert(AlanaFactory.NoManagers.selector);
        factory.createProLock(
            AlanaFactory.CreateProLockParams({
                name: "Pass",
                symbol: "PASS",
                keyPrice: 1 ether,
                expirationDuration: 30 days,
                maxKeys: 100,
                maxKeysPerAddress: 1,
                baseTokenURI: "ipfs://pass/",
                managers: empty,
                transferable: false,
                paymentToken: address(0),
                burnReducesSupply: false
            })
        );
    }

    // ---- Two-step ownership transfer ----

    function test_TwoStepOwnershipTransfer() public {
        address safe = makeAddr("safe");

        vm.prank(owner);
        factory.transferOwnership(safe);

        assertEq(factory.owner(), owner);
        assertEq(factory.pendingOwner(), safe);

        vm.prank(safe);
        factory.acceptOwnership();

        assertEq(factory.owner(), safe);
    }

    // ---- Payment token allow-list ----

    function test_OnlyOwnerCanAddPaymentToken() public {
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6, 0);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSignature("OwnableUnauthorizedAccount(address)", stranger));
        factory.addPaymentToken(address(usdc));

        vm.prank(owner);
        factory.addPaymentToken(address(usdc));
        assertTrue(factory.allowedPaymentTokens(address(usdc)));
    }

    function test_AddPaymentTokenRevertsOnZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(AlanaFactory.ZeroAddress.selector);
        factory.addPaymentToken(address(0));
    }

    function test_CreateLiteLockRevertsWithNonAllowlistedToken() public {
        MockERC20 notAllowed = new MockERC20("Not Allowed", "NOPE", 18, 0);
        vm.prank(owner);
        factory.registerLiteTemplate(address(liteTemplate));

        vm.expectRevert(abi.encodeWithSelector(AlanaFactory.PaymentTokenNotAllowed.selector, address(notAllowed)));
        _createLiteLock(
            "Pass", "PASS", 10e18, 30 days, 100, "ipfs://pass/", lockManager, false, address(notAllowed)
        );
    }

    function test_CreateProLockRevertsWithNonAllowlistedToken() public {
        MockERC20 notAllowed = new MockERC20("Not Allowed", "NOPE", 18, 0);
        vm.prank(owner);
        factory.registerProTemplate(address(proTemplate));

        vm.expectRevert(abi.encodeWithSelector(AlanaFactory.PaymentTokenNotAllowed.selector, address(notAllowed)));
        _createProLock("Pro Pass", "PRO", 10e18, 100, 1, lockManager, address(notAllowed));
    }

    function test_RemovingPaymentTokenDoesNotAffectExistingLocks() public {
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6, 0);
        vm.startPrank(owner);
        factory.registerLiteTemplate(address(liteTemplate));
        factory.addPaymentToken(address(usdc));
        vm.stopPrank();

        address lock =
            _createLiteLock("Pass", "PASS", 10e6, 30 days, 100, "ipfs://pass/", lockManager, false, address(usdc));
        assertEq(AlanaLock(lock).paymentToken(), address(usdc));

        vm.prank(owner);
        factory.removePaymentToken(address(usdc));

        // The already-created lock keeps its payment token even though it's no longer allow-listed
        // for *new* locks.
        assertEq(AlanaLock(lock).paymentToken(), address(usdc));

        vm.expectRevert(abi.encodeWithSelector(AlanaFactory.PaymentTokenNotAllowed.selector, address(usdc)));
        _createLiteLock(
            "Pass2", "PASS2", 10e6, 30 days, 100, "ipfs://pass2/", lockManager, false, address(usdc)
        );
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
