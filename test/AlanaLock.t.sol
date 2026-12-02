// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AlanaFactory} from "../src/AlanaFactory.sol";
import {AlanaLock} from "../src/AlanaLock.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {MaliciousPurchaseReentrant, MaliciousWithdrawReentrant} from "./mocks/MaliciousReceiver.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract AlanaLockTest is Test {
    AlanaFactory internal factory;
    AlanaLock internal lock; // soulbound, 30-day duration, price 1 ether, cap 2
    AlanaLock internal transferableLock;
    AlanaLock internal lifetimeLock;
    AlanaLock internal usdcLock; // soulbound, 30-day duration, price 10 USDC, cap 2
    MockERC20 internal usdc;

    address internal factoryOwner = makeAddr("factoryOwner");
    address internal lockManager = makeAddr("lockManager");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    uint256 internal constant PRICE = 1 ether;
    uint256 internal constant DURATION = 30 days;
    uint256 internal constant CAP = 2;
    uint256 internal constant USDC_PRICE = 10e6;

    function setUp() public {
        factory = new AlanaFactory(factoryOwner);
        AlanaLock template = new AlanaLock();
        usdc = new MockERC20("USD Coin", "USDC", 6, 0);

        vm.startPrank(factoryOwner);
        factory.registerTemplate(address(template));
        factory.setUsdcToken(address(usdc));
        vm.stopPrank();

        lock = AlanaLock(
            _createLock(
                "ALANA Membership Pass", "ALANA", PRICE, DURATION, CAP, "ipfs://pass/", lockManager, false, false
            )
        );
        transferableLock = AlanaLock(
            _createLock(
                "Transferable Pass", "TPASS", PRICE, DURATION, CAP, "ipfs://tpass/", lockManager, true, false
            )
        );
        lifetimeLock = AlanaLock(
            _createLock("Lifetime Pass", "LPASS", PRICE, 0, CAP, "ipfs://lpass/", lockManager, false, false)
        );
        usdcLock = AlanaLock(
            _createLock(
                "USDC Pass", "UPASS", USDC_PRICE, DURATION, CAP, "ipfs://upass/", lockManager, false, true
            )
        );

        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        usdc.mint(alice, 1000e6);
        usdc.mint(bob, 1000e6);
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

    // ---- Core purchase scenario ----

    function test_PurchaseGrantsValidKey() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);

        assertTrue(lock.getHasValidKey(alice));
        assertEq(lock.keyExpirationTimestampFor(alice), block.timestamp + DURATION);
        assertEq(lock.totalSupply(), 1);
        assertEq(lock.ownerOf(1), alice);
    }

    function test_PurchaseAgainExtendsFromCurrentExpiration() public {
        vm.startPrank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);
        uint256 firstExpiration = lock.keyExpirationTimestampFor(alice);

        vm.warp(block.timestamp + 10 days);
        lock.purchase{value: PRICE}(alice, PRICE);
        vm.stopPrank();

        assertEq(lock.keyExpirationTimestampFor(alice), firstExpiration + DURATION);
        assertEq(lock.totalSupply(), 1, "extending must not mint a second key");
    }

    function test_KeyExpiresAfterDurationPasses() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);

        vm.warp(block.timestamp + DURATION + 1);
        assertFalse(lock.getHasValidKey(alice));
    }

    function test_ExpiredHolderExtendingStartsFromNowNotFromStalePast() public {
        vm.startPrank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);
        vm.warp(block.timestamp + DURATION + 100 days); // well past expiration
        lock.purchase{value: PRICE}(alice, PRICE);
        vm.stopPrank();

        assertEq(lock.keyExpirationTimestampFor(alice), block.timestamp + DURATION);
    }

    // ---- Security lessons from section 3 of the brief ----

    /// @dev Lesson: close the check/use price mismatch. A manager price change between the
    ///      buyer's quote and their transaction must revert, not silently charge the new price.
    function test_RevertsOnStalePrice() public {
        uint256 quotedPrice = lock.keyPrice();

        vm.prank(lockManager);
        lock.updateKeyPrice(2 ether);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.PriceMismatch.selector, quotedPrice, 2 ether));
        lock.purchase{value: quotedPrice}(alice, quotedPrice);
    }

    /// @dev Lesson: no "donations" — msg.value must equal the price exactly, not merely >=.
    function test_RevertsOnValueMismatch_Under() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.InsufficientPayment.selector, PRICE, PRICE - 1));
        lock.purchase{value: PRICE - 1}(alice, PRICE);
    }

    function test_RevertsOnValueMismatch_Over() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.InsufficientPayment.selector, PRICE, PRICE + 1));
        lock.purchase{value: PRICE + 1}(alice, PRICE);
    }

    /// @dev Lesson: price must not depend on caller/recipient/referrer — there is no hook or
    ///      referrer parameter in `purchase` at all, so two different buyers pay the same price.
    function test_PriceIsIdenticalForDifferentBuyers() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);

        vm.prank(bob);
        lock.purchase{value: PRICE}(bob, PRICE);

        assertTrue(lock.getHasValidKey(alice));
        assertTrue(lock.getHasValidKey(bob));
    }

    // ---- Supply cap invariant ----

    function test_SupplyCapBlocksNewBuyersNotExtensions() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE); // 1/2
        vm.prank(bob);
        lock.purchase{value: PRICE}(bob, PRICE); // 2/2, at cap

        address carol = makeAddr("carol");
        vm.deal(carol, 1 ether);
        vm.prank(carol);
        vm.expectRevert(AlanaLock.LockSoldOut.selector);
        lock.purchase{value: PRICE}(carol, PRICE);

        // Existing holder can still extend even though the lock is at capacity.
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);
        assertEq(lock.totalSupply(), CAP);
    }

    // ---- Manager-only access control ----

    function test_OnlyManagerCanWithdraw() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.withdraw(payable(alice));
    }

    function test_OnlyManagerCanGrantKeys() public {
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + 1 days;

        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.grantKeys(recipients, expirations);
    }

    function test_OnlyManagerCanUpdatePrice() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.updateKeyPrice(5 ether);
    }

    function test_OnlyManagerCanSetBaseTokenURI() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.setBaseTokenURI("ipfs://evil/");
    }

    function test_ManagerCanUpdateBaseTokenURI() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);

        vm.prank(lockManager);
        lock.setBaseTokenURI("ipfs://new-base/");

        assertEq(lock.tokenURI(1), "ipfs://new-base/1");
    }

    function test_AddLockManagerSucceeds() public {
        address newManager = makeAddr("newManager");
        vm.prank(lockManager);
        lock.addLockManager(newManager);
        assertTrue(lock.isLockManager(newManager));
        assertTrue(lock.isLockManager(lockManager), "original manager must remain a manager too");
        assertEq(lock.getLockManagers().length, 2);
    }

    function test_AddLockManagerRevertsOnZeroAddress() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLock.ZeroAddress.selector);
        lock.addLockManager(address(0));
    }

    function test_AddLockManagerRevertsIfAlreadyManager() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLock.AlreadyManager.selector);
        lock.addLockManager(lockManager);
    }

    function test_RemoveLockManagerSucceeds() public {
        address newManager = makeAddr("newManager");
        vm.startPrank(lockManager);
        lock.addLockManager(newManager);
        lock.removeLockManager(lockManager);
        vm.stopPrank();

        assertFalse(lock.isLockManager(lockManager));
        assertTrue(lock.isLockManager(newManager));
        assertEq(lock.getLockManagers().length, 1);
    }

    function test_RemoveLockManagerRevertsOnLastManager() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLock.CannotRemoveLastManager.selector);
        lock.removeLockManager(lockManager);
    }

    function test_RemoveLockManagerRevertsIfNotAManager() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLock.NotAManager.selector);
        lock.removeLockManager(makeAddr("notAManager"));
    }

    function test_RemovedManagerLosesManagerPrivileges() public {
        address newManager = makeAddr("newManager");
        vm.startPrank(lockManager);
        lock.addLockManager(newManager);
        lock.removeLockManager(lockManager);
        vm.stopPrank();

        vm.prank(lockManager);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.updateKeyPrice(5 ether);
    }

    function test_WithdrawRevertsOnZeroAddress() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLock.ZeroAddress.selector);
        lock.withdraw(payable(address(0)));
    }

    function test_PurchaseRevertsOnZeroRecipient() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.ZeroAddress.selector);
        lock.purchase{value: PRICE}(address(0), PRICE);
    }

    function test_GrantKeysRevertsOnArrayLengthMismatch() public {
        address[] memory recipients = new address[](2);
        uint256[] memory expirations = new uint256[](1);

        vm.prank(lockManager);
        vm.expectRevert(AlanaLock.ArrayLengthMismatch.selector);
        lock.grantKeys(recipients, expirations);
    }

    function test_GrantKeysRevertsOnZeroAddressRecipient() public {
        address[] memory recipients = new address[](1);
        recipients[0] = address(0);
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + 1 days;

        vm.prank(lockManager);
        vm.expectRevert(AlanaLock.ZeroAddress.selector);
        lock.grantKeys(recipients, expirations);
    }

    function _initParams(address[] memory managers, uint256 maxKeys_) internal pure returns (AlanaLock.InitParams memory) {
        return AlanaLock.InitParams({
            managers: managers,
            name: "x",
            symbol: "x",
            keyPrice: 1,
            expirationDuration: 1,
            maxKeys: maxKeys_,
            baseTokenURI: "",
            transferable: false,
            paymentToken: address(0)
        });
    }

    function test_InitializeRevertsOnNoManagers() public {
        AlanaLock freshClone = AlanaLock(Clones.clone(factory.currentTemplate()));
        address[] memory empty = new address[](0);
        vm.expectRevert(AlanaLock.NoManagers.selector);
        freshClone.initialize(_initParams(empty, 1));
    }

    function test_InitializeRevertsOnZeroManagerAddress() public {
        AlanaLock freshClone = AlanaLock(Clones.clone(factory.currentTemplate()));
        vm.expectRevert(AlanaLock.ZeroAddress.selector);
        freshClone.initialize(_initParams(_singleManager(address(0)), 1));
    }

    function test_InitializeRevertsOnZeroMaxKeys() public {
        AlanaLock freshClone = AlanaLock(Clones.clone(factory.currentTemplate()));
        vm.expectRevert(AlanaLock.ZeroMaxKeys.selector);
        freshClone.initialize(_initParams(_singleManager(lockManager), 0));
    }

    // ---- USDC-denominated locks: creators may choose ETH or USDC at creation time ----

    function test_UsdcPurchaseGrantsValidKeyAndPullsExactAllowance() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        usdcLock.purchase(alice, USDC_PRICE);
        vm.stopPrank();

        assertTrue(usdcLock.getHasValidKey(alice));
        assertEq(usdc.balanceOf(address(usdcLock)), USDC_PRICE);
        assertEq(usdc.allowance(alice, address(usdcLock)), 0);
    }

    function test_UsdcPurchaseRevertsWithoutSufficientAllowance() public {
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSignature(
                "ERC20InsufficientAllowance(address,uint256,uint256)", address(usdcLock), 0, USDC_PRICE
            )
        );
        usdcLock.purchase(alice, USDC_PRICE);
    }

    function test_UsdcPurchaseRevertsIfNativeValueAlsoSent() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        vm.expectRevert(AlanaLock.UnexpectedNativePayment.selector);
        usdcLock.purchase{value: 1}(alice, USDC_PRICE);
        vm.stopPrank();
    }

    function test_UsdcWithdrawSendsTokenBalanceNotEth() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        usdcLock.purchase(alice, USDC_PRICE);
        vm.stopPrank();

        address payee = makeAddr("usdcPayee");
        vm.prank(lockManager);
        usdcLock.withdraw(payable(payee));

        assertEq(usdc.balanceOf(payee), USDC_PRICE);
        assertEq(usdc.balanceOf(address(usdcLock)), 0);
        assertEq(payee.balance, 0);
    }

    function test_WithdrawSendsFullBalanceToRequestedAddress() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);

        address payee = makeAddr("payee");
        vm.prank(lockManager);
        lock.withdraw(payable(payee));

        assertEq(payee.balance, PRICE);
        assertEq(address(lock).balance, 0);
    }

    function test_GrantKeysIsFreeAndSetsExpiration() public {
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + 365 days;

        vm.prank(lockManager);
        lock.grantKeys(recipients, expirations);

        assertTrue(lock.getHasValidKey(alice));
        assertEq(lock.keyExpirationTimestampFor(alice), block.timestamp + 365 days);
        assertEq(address(lock).balance, 0);
    }

    // ---- Metadata isolation (design point 4: no global fallback, ever) ----

    function test_TokenURIUsesThisLocksOwnBaseURI() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);
        assertEq(lock.tokenURI(1), "ipfs://pass/1");
    }

    // ---- Transferability is a creator-chosen, per-lock setting ----

    function test_SoulboundLockRevertsOnTransfer() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);

        vm.prank(alice);
        vm.expectRevert(AlanaLock.KeysAreNonTransferable.selector);
        lock.transferFrom(alice, bob, 1);
    }

    function test_TransferableLockAllowsTransferAndMovesKeyOf() public {
        vm.prank(alice);
        transferableLock.purchase{value: PRICE}(alice, PRICE);

        vm.prank(alice);
        transferableLock.transferFrom(alice, bob, 1);

        assertFalse(transferableLock.getHasValidKey(alice));
        assertTrue(transferableLock.getHasValidKey(bob));
        assertEq(transferableLock.ownerOf(1), bob);
    }

    function test_TransferableLockRejectsTransferToExistingHolder() public {
        vm.prank(alice);
        transferableLock.purchase{value: PRICE}(alice, PRICE);
        vm.prank(bob);
        transferableLock.purchase{value: PRICE}(bob, PRICE);

        vm.prank(alice);
        vm.expectRevert(AlanaLock.RecipientAlreadyHasKey.selector);
        transferableLock.transferFrom(alice, bob, 1);
    }

    // ---- Lifetime membership is a creator-chosen, per-lock setting (expirationDuration == 0) ----

    function test_LifetimeMembershipNeverExpires() public {
        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE);

        assertEq(lifetimeLock.keyExpirationTimestampFor(alice), lifetimeLock.LIFETIME());

        vm.warp(block.timestamp + 100 * 365 days);
        assertTrue(lifetimeLock.getHasValidKey(alice));
    }

    function test_LifetimeMembershipCannotBeRepurchased() public {
        vm.startPrank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE);

        vm.expectRevert(AlanaLock.AlreadyLifetimeMember.selector);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE);
        vm.stopPrank();
    }

    // ---- Reentrancy ----

    function test_ReentrantPurchaseIsBlocked() public {
        MaliciousPurchaseReentrant attacker = new MaliciousPurchaseReentrant(lock);
        vm.deal(address(attacker), 10 ether);

        attacker.attack{value: PRICE}();

        assertTrue(attacker.reentered());
        assertTrue(attacker.reentryReverted(), "reentrant purchase call must revert");
        assertEq(lock.totalSupply(), 1, "only the outer purchase should have minted");
    }

    function test_ReentrantWithdrawIsBlocked() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE);

        MaliciousWithdrawReentrant maliciousManager = new MaliciousWithdrawReentrant(lock);
        vm.prank(lockManager);
        lock.addLockManager(address(maliciousManager));

        maliciousManager.attack();

        assertTrue(maliciousManager.reentered());
        assertTrue(maliciousManager.reentryReverted(), "reentrant withdraw call must revert");
        assertEq(address(lock).balance, 0, "full balance should only be withdrawn once");
    }

    // ---- Fuzz: funds accounting + supply cap invariants hold under random purchase sequences ----

    function testFuzz_PurchaseAccountingInvariants(uint8 buyerSeed, uint8 numPurchases) public {
        numPurchases = uint8(bound(numPurchases, 0, 20));
        uint256 expectedBalance;
        uint256 expectedSupply;

        for (uint256 i = 0; i < numPurchases; i++) {
            address buyer = address(uint160(uint256(keccak256(abi.encode(buyerSeed, i % 5)))));
            vm.deal(buyer, PRICE);

            bool wasNewHolder = lock.keyOf(buyer) == 0;
            if (wasNewHolder && expectedSupply >= CAP) {
                vm.prank(buyer);
                vm.expectRevert(AlanaLock.LockSoldOut.selector);
                lock.purchase{value: PRICE}(buyer, PRICE);
                continue;
            }

            vm.prank(buyer);
            lock.purchase{value: PRICE}(buyer, PRICE);
            expectedBalance += PRICE;
            if (wasNewHolder) expectedSupply += 1;
        }

        assertEq(address(lock).balance, expectedBalance);
        assertEq(lock.totalSupply(), expectedSupply);
        assertLe(lock.totalSupply(), CAP);
    }
}
