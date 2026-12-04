// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AlanaFactory} from "../src/AlanaFactory.sol";
import {AlanaLock} from "../src/AlanaLock.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {MaliciousPurchaseReentrant, MaliciousWithdrawReentrant, MaliciousRefundReentrant} from "./mocks/MaliciousReceiver.sol";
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
        factory.registerLiteTemplate(address(template));
        factory.addPaymentToken(address(usdc));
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
                paymentToken: payInUsdc ? address(usdc) : address(0),
                burnReducesSupply: false
            })
        );
    }

    function _createLockWithBurnReducesSupply(
        string memory name,
        string memory symbol,
        uint256 keyPrice,
        uint256 maxKeys_,
        address lockManager_
    ) internal returns (address) {
        return factory.createLiteLock(
            AlanaFactory.CreateLiteLockParams({
                name: name,
                symbol: symbol,
                keyPrice: keyPrice,
                expirationDuration: DURATION,
                maxKeys: maxKeys_,
                baseTokenURI: "ipfs://x/",
                managers: _singleManager(lockManager_),
                transferable: false,
                paymentToken: address(0),
                burnReducesSupply: true
            })
        );
    }

    // ---- Core purchase scenario ----

    function test_PurchaseGrantsValidKey() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

        assertTrue(lock.getHasValidKey(alice));
        assertEq(lock.keyExpirationTimestampFor(alice), block.timestamp + DURATION);
        assertEq(lock.totalSupply(), 1);
        assertEq(lock.ownerOf(1), alice);
    }

    function test_PurchaseAgainExtendsFromCurrentExpiration() public {
        vm.startPrank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 firstExpiration = lock.keyExpirationTimestampFor(alice);

        vm.warp(block.timestamp + 10 days);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        vm.stopPrank();

        assertEq(lock.keyExpirationTimestampFor(alice), firstExpiration + DURATION);
        assertEq(lock.totalSupply(), 1, "extending must not mint a second key");
    }

    function test_KeyExpiresAfterDurationPasses() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

        vm.warp(block.timestamp + DURATION + 1);
        assertFalse(lock.getHasValidKey(alice));
    }

    function test_ExpiredHolderExtendingStartsFromNowNotFromStalePast() public {
        vm.startPrank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        vm.warp(block.timestamp + DURATION + 100 days); // well past expiration
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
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
        lock.purchase{value: quotedPrice}(alice, quotedPrice, address(0));
    }

    /// @dev Lesson: no "donations" — msg.value must equal the price exactly, not merely >=.
    function test_RevertsOnValueMismatch_Under() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.InsufficientPayment.selector, PRICE, PRICE - 1));
        lock.purchase{value: PRICE - 1}(alice, PRICE, address(0));
    }

    function test_RevertsOnValueMismatch_Over() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.InsufficientPayment.selector, PRICE, PRICE + 1));
        lock.purchase{value: PRICE + 1}(alice, PRICE, address(0));
    }

    /// @dev Lesson: price must not depend on caller/recipient — there is no price hook, and the
    ///      `referrer` param only affects where a fee is *credited from the lock's own proceeds*,
    ///      never what the buyer themselves pays, so two different buyers pay the same price.
    function test_PriceIsIdenticalForDifferentBuyers() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

        vm.prank(bob);
        lock.purchase{value: PRICE}(bob, PRICE, address(0));

        assertTrue(lock.getHasValidKey(alice));
        assertTrue(lock.getHasValidKey(bob));
    }

    // ---- Supply cap invariant ----

    function test_SupplyCapBlocksNewBuyersNotExtensions() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0)); // 1/2
        vm.prank(bob);
        lock.purchase{value: PRICE}(bob, PRICE, address(0)); // 2/2, at cap

        address carol = makeAddr("carol");
        vm.deal(carol, 1 ether);
        vm.prank(carol);
        vm.expectRevert(AlanaLock.LockSoldOut.selector);
        lock.purchase{value: PRICE}(carol, PRICE, address(0));

        // Existing holder can still extend even though the lock is at capacity.
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        assertEq(lock.totalSupply(), CAP);
    }

    // ---- Manager-only access control ----

    function test_OnlyManagerCanWithdraw() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.withdraw(address(0), payable(alice), 0);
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
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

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
        lock.withdraw(address(0), payable(address(0)), 0);
    }

    function test_PurchaseRevertsOnZeroRecipient() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.ZeroAddress.selector);
        lock.purchase{value: PRICE}(address(0), PRICE, address(0));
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
            paymentToken: address(0),
            burnReducesSupply: false
        });
    }

    function test_InitializeRevertsOnNoManagers() public {
        AlanaLock freshClone = AlanaLock(Clones.clone(factory.liteTemplate()));
        address[] memory empty = new address[](0);
        vm.expectRevert(AlanaLock.NoManagers.selector);
        freshClone.initialize(_initParams(empty, 1));
    }

    function test_InitializeRevertsOnZeroManagerAddress() public {
        AlanaLock freshClone = AlanaLock(Clones.clone(factory.liteTemplate()));
        vm.expectRevert(AlanaLock.ZeroAddress.selector);
        freshClone.initialize(_initParams(_singleManager(address(0)), 1));
    }

    function test_InitializeRevertsOnZeroMaxKeys() public {
        AlanaLock freshClone = AlanaLock(Clones.clone(factory.liteTemplate()));
        vm.expectRevert(AlanaLock.ZeroMaxKeys.selector);
        freshClone.initialize(_initParams(_singleManager(lockManager), 0));
    }

    // ---- USDC-denominated locks: creators may choose ETH or USDC at creation time ----

    function test_UsdcPurchaseGrantsValidKeyAndPullsExactAllowance() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        usdcLock.purchase(alice, USDC_PRICE, address(0));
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
        usdcLock.purchase(alice, USDC_PRICE, address(0));
    }

    function test_UsdcPurchaseRevertsIfNativeValueAlsoSent() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        vm.expectRevert(AlanaLock.UnexpectedNativePayment.selector);
        usdcLock.purchase{value: 1}(alice, USDC_PRICE, address(0));
        vm.stopPrank();
    }

    function test_UsdcWithdrawSendsTokenBalanceNotEth() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        usdcLock.purchase(alice, USDC_PRICE, address(0));
        vm.stopPrank();

        address payee = makeAddr("usdcPayee");
        vm.prank(lockManager);
        usdcLock.withdraw(address(usdc), payable(payee), 0);

        assertEq(usdc.balanceOf(payee), USDC_PRICE);
        assertEq(usdc.balanceOf(address(usdcLock)), 0);
        assertEq(payee.balance, 0);
    }

    function test_WithdrawSendsFullBalanceToRequestedAddress() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

        address payee = makeAddr("payee");
        vm.prank(lockManager);
        lock.withdraw(address(0), payable(payee), 0);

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
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        assertEq(lock.tokenURI(1), "ipfs://pass/1");
    }

    // ---- Transferability is a creator-chosen, per-lock setting ----

    function test_SoulboundLockRevertsOnTransfer() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

        vm.prank(alice);
        vm.expectRevert(AlanaLock.KeysAreNonTransferable.selector);
        lock.transferFrom(alice, bob, 1);
    }

    function test_TransferableLockAllowsTransferAndMovesKeyOf() public {
        vm.prank(alice);
        transferableLock.purchase{value: PRICE}(alice, PRICE, address(0));

        vm.prank(alice);
        transferableLock.transferFrom(alice, bob, 1);

        assertFalse(transferableLock.getHasValidKey(alice));
        assertTrue(transferableLock.getHasValidKey(bob));
        assertEq(transferableLock.ownerOf(1), bob);
    }

    function test_TransferableLockRejectsTransferToExistingHolder() public {
        vm.prank(alice);
        transferableLock.purchase{value: PRICE}(alice, PRICE, address(0));
        vm.prank(bob);
        transferableLock.purchase{value: PRICE}(bob, PRICE, address(0));

        vm.prank(alice);
        vm.expectRevert(AlanaLock.RecipientAlreadyHasKey.selector);
        transferableLock.transferFrom(alice, bob, 1);
    }

    // ---- Lifetime membership is a creator-chosen, per-lock setting (expirationDuration == 0) ----

    function test_LifetimeMembershipNeverExpires() public {
        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE, address(0));

        assertEq(lifetimeLock.keyExpirationTimestampFor(alice), lifetimeLock.LIFETIME());

        vm.warp(block.timestamp + 100 * 365 days);
        assertTrue(lifetimeLock.getHasValidKey(alice));
    }

    function test_LifetimeMembershipCannotBeRepurchased() public {
        vm.startPrank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE, address(0));

        vm.expectRevert(AlanaLock.AlreadyLifetimeMember.selector);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE, address(0));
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
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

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
                lock.purchase{value: PRICE}(buyer, PRICE, address(0));
                continue;
            }

            vm.prank(buyer);
            lock.purchase{value: PRICE}(buyer, PRICE, address(0));
            expectedBalance += PRICE;
            if (wasNewHolder) expectedSupply += 1;
        }

        assertEq(address(lock).balance, expectedBalance);
        assertEq(lock.totalSupply(), expectedSupply);
        assertLe(lock.totalSupply(), CAP);
    }

    // ---- owner() / isOwner() ----

    function test_OwnerEqualsCreatorAfterCreation() public view {
        assertEq(lock.owner(), lockManager);
        assertTrue(lock.isOwner(lockManager));
    }

    function test_OwnerUnchangedAfterAddingManager() public {
        vm.prank(lockManager);
        lock.addLockManager(alice);
        assertEq(lock.owner(), lockManager);
    }

    function test_RemovingFirstManagerMovesOwnershipToNextInOrder_NotLast() public {
        vm.startPrank(lockManager);
        lock.addLockManager(alice);
        lock.addLockManager(bob);
        vm.stopPrank();
        // Managers in order: [lockManager, alice, bob]

        vm.prank(lockManager);
        vm.expectEmit(true, true, false, false, address(lock));
        emit AlanaLock.OwnershipTransferred(lockManager, alice);
        lock.removeLockManager(lockManager);

        assertEq(lock.owner(), alice, "ownership must pass to the next manager in order, not the last");
    }

    function test_RemovingMiddleManagerLeavesOwnerUnchanged() public {
        vm.startPrank(lockManager);
        lock.addLockManager(alice);
        lock.addLockManager(bob);
        lock.removeLockManager(alice);
        vm.stopPrank();

        assertEq(lock.owner(), lockManager);
    }

    function test_OwnerGrantsNoPrivilegedPower() public {
        // A manager who is NOT owner() (lockManagers[0]) must still be able to do everything a
        // manager can — proving privileged functions check isLockManager, never owner().
        vm.prank(lockManager);
        lock.addLockManager(alice);
        assertTrue(lock.owner() != alice);

        vm.prank(alice);
        lock.updateKeyPrice(2 ether); // would revert if any privileged path checked owner() instead
        assertEq(lock.keyPrice(), 2 ether);
    }

    // ---- burn ----

    function test_OwnerBurnsOwnKeyOnSoulboundLock() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(alice);
        lock.burn(tokenId);

        assertEq(lock.totalSupply(), 0);
        assertEq(lock.keyOf(alice), 0);
        vm.expectRevert();
        lock.ownerOf(tokenId);
    }

    function test_ApprovedAddressCanBurn() public {
        vm.prank(alice);
        transferableLock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = transferableLock.keyOf(alice);

        vm.prank(alice);
        transferableLock.approve(bob, tokenId);

        vm.prank(bob);
        transferableLock.burn(tokenId);

        assertEq(transferableLock.totalSupply(), 0);
    }

    function test_StrangerCannotBurn() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(bob);
        vm.expectRevert(AlanaLock.NotOwnerOrApproved.selector);
        lock.burn(tokenId);
    }

    function test_BurnFreesASlotOnACappedLock() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        vm.prank(bob);
        lock.purchase{value: PRICE}(bob, PRICE, address(0));
        assertEq(lock.totalSupply(), CAP);

        uint256 aliceTokenId = lock.keyOf(alice);
        vm.prank(alice);
        lock.burn(aliceTokenId);

        address carol = makeAddr("carol");
        vm.deal(carol, PRICE);
        vm.prank(carol);
        lock.purchase{value: PRICE}(carol, PRICE, address(0)); // would revert LockSoldOut if the slot didn't free up
        assertEq(lock.totalSupply(), CAP);
    }

    function test_BurnPaysNothingAndLockBalanceUnchanged() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 balanceBefore = address(lock).balance;
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(alice);
        lock.burn(tokenId);

        assertEq(address(lock).balance, balanceBefore);
        assertEq(alice.balance, 100 ether - PRICE, "burn must not refund");
    }

    function test_TokenIdNotReusedAfterBurn() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 firstTokenId = lock.keyOf(alice);

        vm.prank(alice);
        lock.burn(firstTokenId);

        vm.prank(bob);
        lock.purchase{value: PRICE}(bob, PRICE, address(0));
        uint256 secondTokenId = lock.keyOf(bob);

        assertTrue(secondTokenId != firstTokenId);
    }

    // ---- Sales pause ----

    function test_PurchaseRevertsWhilePaused() public {
        vm.prank(lockManager);
        lock.setSalesPaused(true);

        vm.prank(alice);
        vm.expectRevert(AlanaLock.SalesPaused.selector);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
    }

    function test_OtherFunctionsStillWorkWhilePaused() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

        vm.prank(lockManager);
        lock.setSalesPaused(true);

        // Managers can still withdraw.
        vm.prank(lockManager);
        lock.withdraw(address(0), payable(lockManager), 0);

        // Managers can still grant keys.
        address[] memory recipients = new address[](1);
        recipients[0] = bob;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + 1 days;
        vm.prank(lockManager);
        lock.grantKeys(recipients, expirations);

        // Members can still burn their own key.
        uint256 aliceTokenId = lock.keyOf(alice);
        vm.prank(alice);
        lock.burn(aliceTokenId);
    }

    function test_OnlyManagerCanTogglePause() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.setSalesPaused(true);
    }

    function test_ResumingRestoresPurchases() public {
        vm.startPrank(lockManager);
        lock.setSalesPaused(true);
        lock.setSalesPaused(false);
        vm.stopPrank();

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0)); // would revert if still paused
        assertEq(lock.totalSupply(), 1);
    }

    // ---- Editing a lock after creation ----

    function test_CannotSetMaxKeysBelowSupply() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        vm.prank(bob);
        lock.purchase{value: PRICE}(bob, PRICE, address(0));

        vm.prank(lockManager);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.NewMaxKeysBelowSupply.selector, 1, 2));
        lock.updateMaxKeys(1);
    }

    function test_DurationChangeLeavesExistingKeysUntouched() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 expirationBefore = lock.keyExpirationTimestampFor(alice);

        vm.prank(lockManager);
        lock.updateExpirationDuration(1 days);

        assertEq(lock.keyExpirationTimestampFor(alice), expirationBefore);
    }

    function test_OnlyManagerCanUpdateMaxKeysOrDuration() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.updateMaxKeys(5);

        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.updateExpirationDuration(1 days);
    }

    function test_NameAndSymbolUpdateReflectsInNameAndSymbol() public {
        vm.prank(lockManager);
        lock.setNameAndSymbol("New Name", "NEW");

        assertEq(lock.name(), "New Name");
        assertEq(lock.symbol(), "NEW");
    }

    // ---- Withdraw: partial amount + stray token recovery ----

    function test_WithdrawPartialAmountLeavesRemainder() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

        address payee = makeAddr("partialPayee");
        vm.prank(lockManager);
        lock.withdraw(address(0), payable(payee), PRICE / 2);

        assertEq(payee.balance, PRICE / 2);
        assertEq(address(lock).balance, PRICE / 2);
    }

    function test_WithdrawRecoversStrayToken() public {
        MockERC20 strayToken = new MockERC20("Stray", "STRAY", 18, 0);
        strayToken.mint(address(lock), 500 ether);

        address payee = makeAddr("strayPayee");
        vm.prank(lockManager);
        lock.withdraw(address(strayToken), payable(payee), 0);

        assertEq(strayToken.balanceOf(payee), 500 ether);
    }

    // ---- burnReducesSupply ----

    function test_DefaultBurnFreesSlotWithoutReducingCap() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(alice);
        lock.burn(tokenId);

        assertEq(lock.maxKeys(), CAP, "default behavior must never touch maxKeys");
        assertEq(lock.totalSupply(), 0);
    }

    function test_BurnReducesSupplyWhenEnabled() public {
        AlanaLock scarceLock =
            AlanaLock(_createLockWithBurnReducesSupply("Scarce", "SCARCE", PRICE, 10, lockManager));

        vm.prank(alice);
        scarceLock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = scarceLock.keyOf(alice);
        assertEq(scarceLock.maxKeys(), 10);

        vm.prank(alice);
        scarceLock.burn(tokenId);

        assertEq(scarceLock.maxKeys(), 9, "burning must permanently shrink the cap");
        assertEq(scarceLock.totalSupply(), 0);

        // The edition is now capped at 9 forever, not reopened to a new buyer at slot 10.
        vm.prank(bob);
        scarceLock.purchase{value: PRICE}(bob, PRICE, address(0));
        assertEq(scarceLock.totalSupply(), 1);
        assertEq(scarceLock.maxKeys(), 9);
    }

    function test_OnlyManagerCanSetBurnReducesSupply() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.setBurnReducesSupply(true);
    }

    function test_SetBurnReducesSupplyTakesEffectImmediately() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(lockManager);
        lock.setBurnReducesSupply(true);

        vm.prank(alice);
        lock.burn(tokenId);

        assertEq(lock.maxKeys(), CAP - 1);
    }

    // ---- Refunds (cancelAndRefund / expireAndRefundFor) ----

    function test_CancelAndRefundProratesByTimeRemaining() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.warp(block.timestamp + DURATION / 2); // halfway through the 30-day term

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lock.cancelAndRefund(tokenId);

        // Half the term remains, 0 penalty by default -> ~half of PRICE back.
        assertApproxEqAbs(alice.balance - balanceBefore, PRICE / 2, 1e12);
        assertEq(lock.totalSupply(), 0);
        assertFalse(lock.getHasValidKey(alice));
    }

    function test_CancelAndRefundAppliesPenaltyBps() public {
        vm.prank(lockManager);
        lock.setRefundPenaltyBps(1000); // 10%

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);
        // Cancel immediately: ~full term remains, so refund ~= PRICE * 90%.

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lock.cancelAndRefund(tokenId);

        assertApproxEqAbs(alice.balance - balanceBefore, (PRICE * 9000) / 10000, 1e12);
    }

    function test_CancelAndRefundRevertsOnExpiredKey() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.warp(block.timestamp + DURATION + 1);

        vm.prank(alice);
        vm.expectRevert(AlanaLock.KeyAlreadyExpired.selector);
        lock.cancelAndRefund(tokenId);
    }

    function test_CancelAndRefundRevertsOnGrantedFreeKey() public {
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + DURATION;

        vm.prank(lockManager);
        lock.grantKeys(recipients, expirations);
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(alice);
        vm.expectRevert(AlanaLock.NothingToRefund.selector);
        lock.cancelAndRefund(tokenId);
    }

    function test_CancelAndRefundRevertsForStranger() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(bob);
        vm.expectRevert(AlanaLock.NotOwnerOrApproved.selector);
        lock.cancelAndRefund(tokenId);
    }

    function test_CancelAndRefundRevertsIfLockBalanceInsufficient() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        // Manager withdraws everything before alice can claim her refund.
        vm.prank(lockManager);
        lock.withdraw(address(0), payable(lockManager), 0);

        vm.prank(alice);
        vm.expectRevert(); // InsufficientLockBalance(...)
        lock.cancelAndRefund(tokenId);

        // And the key must still be intact — a reverted refund must not have burned it.
        assertTrue(lock.getHasValidKey(alice));
    }

    function test_LifetimeKeyRefundRevertsWhenWindowIsZero() public {
        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lifetimeLock.keyOf(alice);

        vm.prank(alice);
        vm.expectRevert(AlanaLock.RefundWindowClosed.selector);
        lifetimeLock.cancelAndRefund(tokenId);
    }

    function test_LifetimeKeyRefundSucceedsWithinWindow() public {
        vm.prank(lockManager);
        lifetimeLock.setLifetimeRefundWindowSeconds(1 days);

        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lifetimeLock.keyOf(alice);

        vm.warp(block.timestamp + 12 hours); // within the 1-day window

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lifetimeLock.cancelAndRefund(tokenId);

        assertEq(alice.balance - balanceBefore, PRICE); // 0 penalty by default -> full refund
        assertFalse(lifetimeLock.getHasValidKey(alice));
    }

    function test_LifetimeKeyRefundRevertsAfterWindowCloses() public {
        vm.prank(lockManager);
        lifetimeLock.setLifetimeRefundWindowSeconds(1 days);

        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lifetimeLock.keyOf(alice);

        vm.warp(block.timestamp + 1 days + 1);

        vm.prank(alice);
        vm.expectRevert(AlanaLock.RefundWindowClosed.selector);
        lifetimeLock.cancelAndRefund(tokenId);
    }

    function test_ExtendingResetsRefundBasisToLatestPurchaseOnly() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0)); // term 1: 30 days for PRICE

        vm.warp(block.timestamp + DURATION - 1 days); // 1 day left on term 1

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0)); // term 2: +30 days for another PRICE
        uint256 tokenId = lock.keyOf(alice);
        // Expiration now ~59 days out, but only the most recent PRICE/30-day purchase should be
        // refundable — never more than PRICE, regardless of total time left on the key.

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lock.cancelAndRefund(tokenId);

        assertLe(alice.balance - balanceBefore, PRICE);
    }

    function test_OnlyManagerCanSetRefundPenaltyBps() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.setRefundPenaltyBps(500);
    }

    function test_SetRefundPenaltyBpsRevertsAboveMax() public {
        vm.prank(lockManager);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.InvalidBps.selector, 10001));
        lock.setRefundPenaltyBps(10001);
    }

    function test_OnlyManagerCanSetLifetimeRefundWindow() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.setLifetimeRefundWindowSeconds(1 days);
    }

    function test_ExpireAndRefundForLetsManagerRefundArbitraryAmount() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        uint256 balanceBefore = alice.balance;
        vm.prank(lockManager);
        lock.expireAndRefundFor(tokenId, PRICE / 4); // manager's own discretionary amount

        assertEq(alice.balance - balanceBefore, PRICE / 4);
        assertFalse(lock.getHasValidKey(alice));
    }

    function test_ExpireAndRefundForWorksOnGrantedFreeKey() public {
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + DURATION;

        vm.prank(lockManager);
        lock.grantKeys(recipients, expirations);
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(lockManager);
        lock.expireAndRefundFor(tokenId, 0); // no payout owed, just revokes the key

        assertFalse(lock.getHasValidKey(alice));
    }

    function test_OnlyManagerCanCallExpireAndRefundFor() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.prank(bob);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.expireAndRefundFor(tokenId, PRICE);
    }

    function test_CancelAndRefundRespectsBurnReducesSupply() public {
        AlanaLock scarceLock =
            AlanaLock(_createLockWithBurnReducesSupply("Scarce", "SCARCE", PRICE, 10, lockManager));

        vm.prank(alice);
        scarceLock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = scarceLock.keyOf(alice);

        vm.prank(alice);
        scarceLock.cancelAndRefund(tokenId);

        assertEq(scarceLock.maxKeys(), 9);
    }

    function test_PreviewRefundMatchesActualRefundForTimeLimitedKey() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 tokenId = lock.keyOf(alice);

        vm.warp(block.timestamp + DURATION / 4);

        (uint256 previewAmount, bool eligible) = lock.previewRefund(tokenId);
        assertTrue(eligible);

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lock.cancelAndRefund(tokenId);

        assertEq(alice.balance - balanceBefore, previewAmount);
    }

    function test_PreviewRefundIneligibleCases() public {
        // Expired key.
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));
        uint256 expiredTokenId = lock.keyOf(alice);
        vm.warp(block.timestamp + DURATION + 1);
        (uint256 amount1, bool eligible1) = lock.previewRefund(expiredTokenId);
        assertEq(amount1, 0);
        assertFalse(eligible1);

        // Granted (free) key.
        address[] memory recipients = new address[](1);
        recipients[0] = bob;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + DURATION;
        vm.prank(lockManager);
        lock.grantKeys(recipients, expirations);
        (uint256 amount2, bool eligible2) = lock.previewRefund(lock.keyOf(bob));
        assertEq(amount2, 0);
        assertFalse(eligible2);

        // Lifetime key, window disabled (default).
        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, PRICE, address(0));
        (uint256 amount3, bool eligible3) = lifetimeLock.previewRefund(lifetimeLock.keyOf(alice));
        assertEq(amount3, 0);
        assertFalse(eligible3);
    }

    function test_CancelAndRefundPaysOutInErc20WhenLockUsesOne() public {
        vm.prank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        vm.prank(alice);
        usdcLock.purchase(alice, USDC_PRICE, address(0));
        uint256 tokenId = usdcLock.keyOf(alice);

        uint256 balanceBefore = usdc.balanceOf(alice);
        vm.prank(alice);
        usdcLock.cancelAndRefund(tokenId);

        assertApproxEqAbs(usdc.balanceOf(alice) - balanceBefore, USDC_PRICE, 1);
        assertEq(usdc.balanceOf(address(usdcLock)), 0);
    }

    function test_ReentrantCancelAndRefundCannotReenterPurchase() public {
        MaliciousRefundReentrant attacker = new MaliciousRefundReentrant(lock);
        vm.deal(address(attacker), 10 ether);

        attacker.buy{value: PRICE}();
        uint256 tokenId = lock.keyOf(address(attacker));

        attacker.cancel(tokenId);

        assertTrue(attacker.reentered());
        assertTrue(attacker.reentryReverted());
    }

    // ---- Referral fees ----

    address internal referrer = makeAddr("referrer");

    function test_PurchaseAccruesDefaultReferrerFee() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(500); // 5%

        uint256 aliceBalanceBefore = alice.balance;
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, referrer);

        assertEq(aliceBalanceBefore - alice.balance, PRICE, "buyer pays exactly keyPrice, fee is not added on top");
        assertEq(lock.referrerBalance(referrer), (PRICE * 500) / 10000);
        assertEq(lock.referrerReserve(), (PRICE * 500) / 10000);
    }

    function test_ReferrerFeeBpsForResolvesDefaultThenOverride() public {
        assertEq(lock.referrerFeeBpsFor(referrer), 0);

        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(500);
        assertEq(lock.referrerFeeBpsFor(referrer), 500);

        vm.prank(lockManager);
        lock.setReferrerFeeBps(referrer, 2000);
        assertEq(lock.referrerFeeBpsFor(referrer), 2000);

        // A different, never-overridden referrer still gets the default.
        assertEq(lock.referrerFeeBpsFor(makeAddr("otherReferrer")), 500);
    }

    function test_ReferrerOverrideTakesPrecedenceOverDefault() public {
        vm.startPrank(lockManager);
        lock.setDefaultReferrerFeeBps(500);
        lock.setReferrerFeeBps(referrer, 2000); // this referrer negotiated 20%
        vm.stopPrank();

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, referrer);

        assertEq(lock.referrerBalance(referrer), (PRICE * 2000) / 10000);
    }

    function test_SelfReferralDoesNotAccrueFee() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(500);

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, alice); // alice refers herself

        assertEq(lock.referrerBalance(alice), 0);
        assertEq(lock.referrerReserve(), 0);
    }

    function test_NoReferrerMeansNoFee() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(500);

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, address(0));

        assertEq(lock.referrerReserve(), 0);
    }

    function test_WithdrawReferrerFeesPaysAndZeroesBalance() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(500);
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, referrer);

        uint256 expectedFee = (PRICE * 500) / 10000;
        uint256 balanceBefore = referrer.balance;

        vm.prank(referrer);
        lock.withdrawReferrerFees();

        assertEq(referrer.balance - balanceBefore, expectedFee);
        assertEq(lock.referrerBalance(referrer), 0);
        assertEq(lock.referrerReserve(), 0);
    }

    function test_WithdrawReferrerFeesRevertsWhenNothingAccrued() public {
        vm.prank(referrer);
        vm.expectRevert(AlanaLock.NoReferrerBalance.selector);
        lock.withdrawReferrerFees();
    }

    function test_ManagerWithdrawRespectsReferrerReserve() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(1000); // 10%
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, PRICE, referrer);

        uint256 fee = (PRICE * 1000) / 10000;

        vm.prank(lockManager);
        lock.withdraw(address(0), payable(lockManager), 0); // "withdraw all"

        // The referrer's share must still be in the contract, and still claimable.
        assertEq(address(lock).balance, fee);
        vm.prank(referrer);
        lock.withdrawReferrerFees();
        assertEq(address(lock).balance, 0);
    }

    function test_OnlyManagerCanSetReferrerFees() public {
        vm.startPrank(alice);
        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.setDefaultReferrerFeeBps(500);

        vm.expectRevert(AlanaLock.NotLockManager.selector);
        lock.setReferrerFeeBps(referrer, 500);
        vm.stopPrank();
    }

    function test_SetDefaultReferrerFeeBpsRevertsAboveMax() public {
        vm.prank(lockManager);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.InvalidBps.selector, 10001));
        lock.setDefaultReferrerFeeBps(10001);
    }

    function test_SetReferrerFeeBpsRevertsAboveMax() public {
        vm.prank(lockManager);
        vm.expectRevert(abi.encodeWithSelector(AlanaLock.InvalidBps.selector, 10001));
        lock.setReferrerFeeBps(referrer, 10001);
    }

    function test_ReferrerFeePaysOutInErc20WhenLockUsesOne() public {
        vm.prank(lockManager);
        usdcLock.setDefaultReferrerFeeBps(500);

        vm.prank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        vm.prank(alice);
        usdcLock.purchase(alice, USDC_PRICE, referrer);

        uint256 expectedFee = (USDC_PRICE * 500) / 10000;
        assertEq(usdcLock.referrerBalance(referrer), expectedFee);

        uint256 balanceBefore = usdc.balanceOf(referrer);
        vm.prank(referrer);
        usdcLock.withdrawReferrerFees();
        assertEq(usdc.balanceOf(referrer) - balanceBefore, expectedFee);
    }
}
