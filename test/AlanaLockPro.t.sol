// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {AlanaFactory} from "../src/AlanaFactory.sol";
import {AlanaLockPro} from "../src/AlanaLockPro.sol";
import {
    MaliciousPurchaseReentrantPro,
    MaliciousWithdrawReentrantPro,
    MaliciousRefundReentrantPro
} from "./mocks/MaliciousReceiver.sol";
import {MockERC20} from "./mocks/MockERC20.sol";

contract AlanaLockProTest is Test {
    AlanaFactory internal factory;
    AlanaLockPro internal lock; // soulbound, 30-day duration, price 1 ether, maxKeysPerAddress 1
    AlanaLockPro internal multiKeyLock; // same, but maxKeysPerAddress 3
    AlanaLockPro internal transferableMultiKeyLock; // transferable, maxKeysPerAddress 2
    AlanaLockPro internal usdcLock;
    MockERC20 internal usdc;

    address internal factoryOwner = makeAddr("factoryOwner");
    address internal lockManager = makeAddr("lockManager");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    uint256 internal constant PRICE = 1 ether;
    uint256 internal constant DURATION = 30 days;
    uint256 internal constant CAP = 10;
    uint256 internal constant USDC_PRICE = 10e6;

    function setUp() public {
        factory = new AlanaFactory(factoryOwner);
        AlanaLockPro template = new AlanaLockPro();
        usdc = new MockERC20("USD Coin", "USDC", 6, 0);

        vm.startPrank(factoryOwner);
        factory.registerProTemplate(address(template));
        factory.addPaymentToken(address(usdc));
        vm.stopPrank();

        lock = AlanaLockPro(_createLock("Default", "DEF", PRICE, DURATION, CAP, 1, lockManager, false, address(0)));
        multiKeyLock =
            AlanaLockPro(_createLock("Multi", "MULTI", PRICE, DURATION, CAP, 3, lockManager, false, address(0)));
        transferableMultiKeyLock = AlanaLockPro(
            _createLock("TMulti", "TMULTI", PRICE, DURATION, CAP, 2, lockManager, true, address(0))
        );
        usdcLock = AlanaLockPro(
            _createLock("USDC", "USDCL", USDC_PRICE, DURATION, CAP, 2, lockManager, false, address(usdc))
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
        uint256 maxKeysPerAddress,
        address lockManager_,
        bool transferable,
        address paymentToken
    ) internal returns (address) {
        return factory.createProLock(
            AlanaFactory.CreateProLockParams({
                name: name,
                symbol: symbol,
                keyPrice: keyPrice,
                expirationDuration: expirationDuration,
                maxKeys: maxKeys,
                maxKeysPerAddress: maxKeysPerAddress,
                baseTokenURI: "ipfs://pro/",
                managers: _singleManager(lockManager_),
                transferable: transferable,
                paymentToken: paymentToken,
                burnReducesSupply: false
            })
        );
    }

    function _createLockWithBurnReducesSupply(
        string memory name,
        string memory symbol,
        uint256 keyPrice,
        uint256 maxKeys,
        address lockManager_
    ) internal returns (address) {
        return factory.createProLock(
            AlanaFactory.CreateProLockParams({
                name: name,
                symbol: symbol,
                keyPrice: keyPrice,
                expirationDuration: DURATION,
                maxKeys: maxKeys,
                maxKeysPerAddress: 1,
                baseTokenURI: "ipfs://pro/",
                managers: _singleManager(lockManager_),
                transferable: false,
                paymentToken: address(0),
                burnReducesSupply: true
            })
        );
    }

    // ---- Default lock (maxKeysPerAddress == 1) behaves exactly like AlanaLock ----

    function test_DefaultLockBehavesExactlyAsBefore() public {
        vm.startPrank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        assertEq(lock.totalKeys(alice), 1);
        assertTrue(lock.getHasValidKey(alice));
        uint256 firstExpiration = lock.keyExpirationTimestampForId(lock.tokenOfOwnerByIndex(alice, 0));

        // Buying again (tokenIdToExtend = 0) extends the existing key instead of minting a second.
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        vm.stopPrank();

        assertEq(lock.totalKeys(alice), 1, "default lock must never mint a second key");
        uint256 secondTokenId = lock.tokenOfOwnerByIndex(alice, 0);
        assertEq(lock.keyExpirationTimestampForId(secondTokenId), firstExpiration + DURATION);
    }

    // ---- Multi-key purchase / limit / extension ----

    function test_LockWithLimitThreeMintsThreeKeysThenReverts() public {
        vm.startPrank(alice);
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        assertEq(multiKeyLock.totalKeys(alice), 3);

        vm.expectRevert(AlanaLockPro.MaxKeysPerAddressReached.selector);
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        vm.stopPrank();
    }

    function test_ExtensionTargetsTheChosenKey() public {
        vm.startPrank(alice);
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // tokenId 1
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // tokenId 2
        vm.stopPrank();

        uint256 firstTokenId = multiKeyLock.tokenOfOwnerByIndex(alice, 0);
        uint256 secondTokenId = multiKeyLock.tokenOfOwnerByIndex(alice, 1);
        uint256 secondExpirationBefore = multiKeyLock.keyExpirationTimestampForId(secondTokenId);

        vm.prank(alice);
        multiKeyLock.purchase{value: PRICE}(alice, firstTokenId, PRICE, address(0));

        assertEq(
            multiKeyLock.keyExpirationTimestampForId(firstTokenId),
            block.timestamp + DURATION + DURATION,
            "explicitly targeted key must extend"
        );
        assertEq(
            multiKeyLock.keyExpirationTimestampForId(secondTokenId),
            secondExpirationBefore,
            "non-targeted key must be untouched"
        );
        assertEq(multiKeyLock.totalKeys(alice), 2, "extending must not mint a new key");
    }

    function test_ExtensionRevertsIfCallerIsNotTheTokenOwner() public {
        vm.prank(alice);
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = multiKeyLock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(bob);
        vm.expectRevert(AlanaLockPro.NotKeyOwner.selector);
        multiKeyLock.purchase{value: PRICE}(bob, tokenId, PRICE, address(0));
    }

    // ---- Transfers respect the recipient's limit ----

    function test_TransferRespectsRecipientLimit() public {
        vm.prank(bob);
        transferableMultiKeyLock.purchase{value: PRICE}(bob, 0, PRICE, address(0));
        vm.prank(bob);
        transferableMultiKeyLock.purchase{value: PRICE}(bob, 0, PRICE, address(0));
        assertEq(transferableMultiKeyLock.totalKeys(bob), 2, "bob is now at the cap of 2");

        vm.prank(alice);
        transferableMultiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 aliceTokenId = transferableMultiKeyLock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.MaxKeysPerAddressReached.selector);
        transferableMultiKeyLock.transferFrom(alice, bob, aliceTokenId);
    }

    function test_TransferSucceedsWhenRecipientUnderLimit() public {
        vm.prank(alice);
        transferableMultiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = transferableMultiKeyLock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(alice);
        transferableMultiKeyLock.transferFrom(alice, bob, tokenId);

        assertEq(transferableMultiKeyLock.ownerOf(tokenId), bob);
        assertEq(transferableMultiKeyLock.totalKeys(alice), 0);
        assertEq(transferableMultiKeyLock.totalKeys(bob), 1);
    }

    // ---- Supply cap counts all keys ----

    function test_SupplyCapCountsAllKeysAcrossAllHolders() public {
        AlanaLockPro smallCap = AlanaLockPro(
            _createLock("Small", "SMALL", PRICE, DURATION, 2, 3, lockManager, false, address(0))
        );

        vm.prank(alice);
        smallCap.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // 1/2, alice's 1st key
        vm.prank(alice);
        smallCap.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // 2/2, alice's 2nd key (still under her own per-address limit of 3)

        vm.prank(bob);
        vm.expectRevert(AlanaLockPro.LockSoldOut.selector);
        smallCap.purchase{value: PRICE}(bob, 0, PRICE, address(0));

        assertEq(smallCap.totalSupply(), 2);
    }

    // ---- Enumeration after mints, transfers, and burns ----

    function test_EnumerateAllKeysOfAnOwnerAfterMintsTransfersAndBurns() public {
        vm.startPrank(alice);
        transferableMultiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // tokenId A
        transferableMultiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // tokenId B
        vm.stopPrank();

        assertEq(transferableMultiKeyLock.balanceOf(alice), 2);
        uint256 tokenA = transferableMultiKeyLock.tokenOfOwnerByIndex(alice, 0);
        uint256 tokenB = transferableMultiKeyLock.tokenOfOwnerByIndex(alice, 1);
        assertTrue(tokenA != tokenB);

        // Transfer one away.
        vm.prank(alice);
        transferableMultiKeyLock.transferFrom(alice, bob, tokenB);
        assertEq(transferableMultiKeyLock.balanceOf(alice), 1);
        assertEq(transferableMultiKeyLock.tokenOfOwnerByIndex(alice, 0), tokenA);
        assertEq(transferableMultiKeyLock.balanceOf(bob), 1);
        assertEq(transferableMultiKeyLock.tokenOfOwnerByIndex(bob, 0), tokenB);

        // Burn the remaining one.
        vm.prank(alice);
        transferableMultiKeyLock.burn(tokenA);
        assertEq(transferableMultiKeyLock.balanceOf(alice), 0);
        assertEq(transferableMultiKeyLock.totalSupply(), 1);
        assertEq(transferableMultiKeyLock.tokenByIndex(0), tokenB);
    }

    // ---- getHasValidKey / totalKeys across multiple keys ----

    function test_GetHasValidKeyTrueIfAnyKeyValid() public {
        vm.startPrank(alice);
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 soonExpiring = multiKeyLock.tokenOfOwnerByIndex(alice, 0);
        vm.stopPrank();

        vm.warp(block.timestamp + DURATION + 1);
        assertFalse(multiKeyLock.getHasValidKey(alice));

        vm.prank(alice);
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // fresh second key
        assertTrue(multiKeyLock.getHasValidKey(alice));
        assertEq(multiKeyLock.totalKeys(alice), 2, "the expired key is still held, just expired");

        soonExpiring; // silence unused-var warning; kept for readability of the scenario
    }

    // ---- maxKeysPerAddress editing ----

    function test_LoweringMaxKeysPerAddressDoesNotRevokeExistingKeys() public {
        vm.startPrank(alice);
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        vm.stopPrank();
        assertEq(multiKeyLock.totalKeys(alice), 3);

        vm.prank(lockManager);
        multiKeyLock.updateMaxKeysPerAddress(1);

        assertEq(multiKeyLock.totalKeys(alice), 3, "existing keys must not be revoked retroactively");
        assertTrue(multiKeyLock.getHasValidKey(alice));

        // But alice can't acquire a fourth key now that she's over the new cap.
        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.MaxKeysPerAddressReached.selector);
        multiKeyLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
    }

    function test_UpdateMaxKeysPerAddressRevertsOnZero() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLockPro.ZeroMaxKeysPerAddress.selector);
        multiKeyLock.updateMaxKeysPerAddress(0);
    }

    function test_InitializeRevertsOnZeroMaxKeysPerAddress() public {
        vm.expectRevert(AlanaLockPro.ZeroMaxKeysPerAddress.selector);
        _createLock("Bad", "BAD", PRICE, DURATION, CAP, 0, lockManager, false, address(0));
    }

    // ---- USDC path ----

    function test_UsdcPurchaseGrantsValidKey() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        usdcLock.purchase(alice, 0, USDC_PRICE, address(0));
        vm.stopPrank();

        assertTrue(usdcLock.getHasValidKey(alice));
        assertEq(usdc.balanceOf(address(usdcLock)), USDC_PRICE);
    }

    // ---- owner() / burn / sales pause / editing (ported baseline, same contract class) ----

    function test_OwnerEqualsCreatorAfterCreation() public view {
        assertEq(lock.owner(), lockManager);
        assertTrue(lock.isOwner(lockManager));
    }

    function test_BurnFreesASlotOnACappedLock() public {
        AlanaLockPro tinyCap = AlanaLockPro(
            _createLock("Tiny", "TINY", PRICE, DURATION, 1, 1, lockManager, false, address(0))
        );
        vm.prank(alice);
        tinyCap.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        assertEq(tinyCap.totalSupply(), 1);

        uint256 tokenId = tinyCap.tokenOfOwnerByIndex(alice, 0);
        vm.prank(alice);
        tinyCap.burn(tokenId);

        vm.prank(bob);
        tinyCap.purchase{value: PRICE}(bob, 0, PRICE, address(0)); // would revert LockSoldOut if the slot didn't free up
        assertEq(tinyCap.totalSupply(), 1);
    }

    function test_PurchaseRevertsWhilePaused() public {
        vm.prank(lockManager);
        lock.setSalesPaused(true);

        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.SalesPaused.selector);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
    }

    function test_CannotSetMaxKeysBelowSupply() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));

        vm.prank(lockManager);
        vm.expectRevert(abi.encodeWithSelector(AlanaLockPro.NewMaxKeysBelowSupply.selector, 0, 1));
        lock.updateMaxKeys(0);
    }

    function test_WithdrawPartialAmountLeavesRemainder() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));

        address payee = makeAddr("payee");
        vm.prank(lockManager);
        lock.withdraw(address(0), payable(payee), PRICE / 2);

        assertEq(payee.balance, PRICE / 2);
        assertEq(address(lock).balance, PRICE / 2);
    }

    function test_WithdrawRecoversStrayToken() public {
        MockERC20 stray = new MockERC20("Stray", "STRAY", 18, 0);
        stray.mint(address(lock), 500 ether);

        address payee = makeAddr("strayPayee");
        vm.prank(lockManager);
        lock.withdraw(address(stray), payable(payee), 0);

        assertEq(stray.balanceOf(payee), 500 ether);
    }

    function test_UsdcWithdrawSendsTokenBalance() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        usdcLock.purchase(alice, 0, USDC_PRICE, address(0));
        vm.stopPrank();

        address payee = makeAddr("usdcPayee");
        vm.prank(lockManager);
        usdcLock.withdraw(address(usdc), payable(payee), 0);

        assertEq(usdc.balanceOf(payee), USDC_PRICE);
    }

    // ---- initialize reverts ----

    function test_InitializeRevertsOnNoManagers() public {
        address[] memory empty = new address[](0);
        vm.expectRevert(AlanaFactory.NoManagers.selector);
        factory.createProLock(
            AlanaFactory.CreateProLockParams({
                name: "Bad",
                symbol: "BAD",
                keyPrice: PRICE,
                expirationDuration: DURATION,
                maxKeys: CAP,
                maxKeysPerAddress: 1,
                baseTokenURI: "ipfs://bad/",
                managers: empty,
                transferable: false,
                paymentToken: address(0),
                burnReducesSupply: false
            })
        );
    }

    function test_InitializeRevertsOnZeroMaxKeys() public {
        vm.expectRevert(AlanaLockPro.ZeroMaxKeys.selector);
        _createLock("Bad", "BAD", PRICE, DURATION, 0, 1, lockManager, false, address(0));
    }

    // ---- purchase() revert paths ----

    function test_PurchaseRevertsOnZeroRecipient() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.ZeroAddress.selector);
        lock.purchase{value: PRICE}(address(0), 0, PRICE, address(0));
    }

    function test_RevertsOnStalePrice() public {
        vm.prank(lockManager);
        lock.updateKeyPrice(2 ether);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlanaLockPro.PriceMismatch.selector, PRICE, 2 ether));
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
    }

    function test_RevertsOnValueMismatch_Under() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlanaLockPro.InsufficientPayment.selector, PRICE, PRICE - 1));
        lock.purchase{value: PRICE - 1}(alice, 0, PRICE, address(0));
    }

    function test_RevertsOnValueMismatch_Over() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(AlanaLockPro.InsufficientPayment.selector, PRICE, PRICE + 1));
        lock.purchase{value: PRICE + 1}(alice, 0, PRICE, address(0));
    }

    function test_UsdcPurchaseRevertsIfNativeValueAlsoSent() public {
        vm.startPrank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        vm.expectRevert(AlanaLockPro.UnexpectedNativePayment.selector);
        usdcLock.purchase{value: 1}(alice, 0, USDC_PRICE, address(0));
        vm.stopPrank();
    }

    function test_SupplyCapBlocksNewBuyersNotExtensions() public {
        AlanaLockPro tinyCap = AlanaLockPro(
            _createLock("Tiny", "TINY", PRICE, DURATION, 1, 1, lockManager, false, address(0))
        );
        vm.prank(alice);
        tinyCap.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // 1/1, at cap

        vm.prank(bob);
        vm.expectRevert(AlanaLockPro.LockSoldOut.selector);
        tinyCap.purchase{value: PRICE}(bob, 0, PRICE, address(0));

        // Alice can still extend even though the lock is at capacity.
        vm.prank(alice);
        tinyCap.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        assertEq(tinyCap.totalSupply(), 1);
    }

    function test_LifetimeMembershipCannotBeRepurchased() public {
        AlanaLockPro lifetimeLock = AlanaLockPro(
            _createLock("Lifetime", "LIFE", PRICE, 0, CAP, 1, lockManager, false, address(0))
        );
        vm.startPrank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        assertEq(lifetimeLock.keyExpirationTimestampForId(lifetimeLock.tokenOfOwnerByIndex(alice, 0)), lifetimeLock.LIFETIME());

        vm.expectRevert(AlanaLockPro.AlreadyLifetimeMember.selector);
        lifetimeLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        vm.stopPrank();
    }

    // ---- transfers: soulbound revert + non-transferable default ----

    function test_SoulboundLockRevertsOnTransfer() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // `lock` is soulbound (transferable = false)
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.KeysAreNonTransferable.selector);
        lock.transferFrom(alice, bob, tokenId);
    }

    // ---- grantKeys ----

    function test_GrantKeysIsFreeAndSetsExpiration() public {
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + 1 days;

        vm.prank(lockManager);
        lock.grantKeys(recipients, expirations);

        assertEq(lock.totalKeys(alice), 1);
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);
        assertEq(lock.keyExpirationTimestampForId(tokenId), expirations[0]);
        assertEq(alice.balance, 100 ether, "grantKeys must not charge the recipient");
    }

    function test_GrantKeysRevertsOnArrayLengthMismatch() public {
        address[] memory recipients = new address[](2);
        recipients[0] = alice;
        recipients[1] = bob;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + 1 days;

        vm.prank(lockManager);
        vm.expectRevert(AlanaLockPro.ArrayLengthMismatch.selector);
        lock.grantKeys(recipients, expirations);
    }

    function test_OnlyManagerCanGrantKeys() public {
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + 1 days;

        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.grantKeys(recipients, expirations);
    }

    // ---- base URI / tokenURI / name+symbol ----

    function test_TokenURIUsesThisLocksOwnBaseURI() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        assertEq(lock.tokenURI(tokenId), string.concat("ipfs://pro/", vm.toString(tokenId)));
    }

    function test_ManagerCanUpdateBaseTokenURI() public {
        vm.prank(lockManager);
        lock.setBaseTokenURI("ipfs://new/");

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);
        assertEq(lock.tokenURI(tokenId), string.concat("ipfs://new/", vm.toString(tokenId)));
    }

    function test_NameAndSymbolUpdateReflectsInNameAndSymbol() public {
        vm.prank(lockManager);
        lock.setNameAndSymbol("New Name", "NEW");

        assertEq(lock.name(), "New Name");
        assertEq(lock.symbol(), "NEW");
    }

    // ---- updateKeyPrice / updateExpirationDuration ----

    function test_OnlyManagerCanUpdatePrice() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.updateKeyPrice(2 ether);
    }

    function test_DurationChangeLeavesExistingKeysUntouched() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);
        uint256 expirationBefore = lock.keyExpirationTimestampForId(tokenId);

        vm.prank(lockManager);
        lock.updateExpirationDuration(1 days);

        assertEq(lock.keyExpirationTimestampForId(tokenId), expirationBefore);
    }

    // ---- lock managers: add / remove / ordering / owner() interplay ----

    function test_AddLockManagerSucceeds() public {
        vm.prank(lockManager);
        lock.addLockManager(alice);

        assertTrue(lock.isLockManager(alice));
        assertEq(lock.getLockManagers().length, 2);
    }

    function test_AddLockManagerRevertsOnZeroAddress() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLockPro.ZeroAddress.selector);
        lock.addLockManager(address(0));
    }

    function test_AddLockManagerRevertsIfAlreadyManager() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLockPro.AlreadyManager.selector);
        lock.addLockManager(lockManager);
    }

    function test_RemoveLockManagerRevertsOnLastManager() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLockPro.CannotRemoveLastManager.selector);
        lock.removeLockManager(lockManager);
    }

    function test_RemoveLockManagerRevertsIfNotAManager() public {
        vm.prank(lockManager);
        vm.expectRevert(AlanaLockPro.NotAManager.selector);
        lock.removeLockManager(alice);
    }

    function test_RemovingFirstManagerMovesOwnershipToNextInOrder() public {
        vm.startPrank(lockManager);
        lock.addLockManager(alice);
        lock.addLockManager(bob);

        vm.expectEmit(true, true, false, false, address(lock));
        emit AlanaLockPro.OwnershipTransferred(lockManager, alice);
        lock.removeLockManager(lockManager);
        vm.stopPrank();

        assertEq(lock.owner(), alice);
        assertFalse(lock.isLockManager(lockManager));
    }

    function test_RemovedManagerLosesManagerPrivileges() public {
        vm.startPrank(lockManager);
        lock.addLockManager(alice);
        lock.removeLockManager(lockManager);
        vm.stopPrank();

        vm.prank(lockManager);
        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.updateKeyPrice(5 ether);
    }

    // ---- reentrancy ----

    function test_ReentrantPurchaseIsBlocked() public {
        MaliciousPurchaseReentrantPro attacker = new MaliciousPurchaseReentrantPro(lock);
        vm.deal(address(attacker), 10 ether);

        attacker.attack{value: PRICE}();

        assertTrue(attacker.reentered());
        assertTrue(attacker.reentryReverted(), "reentrant purchase call must revert");
        assertEq(lock.totalSupply(), 1, "only the outer purchase should have minted");
    }

    function test_ReentrantWithdrawIsBlocked() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));

        MaliciousWithdrawReentrantPro maliciousManager = new MaliciousWithdrawReentrantPro(lock);
        vm.prank(lockManager);
        lock.addLockManager(address(maliciousManager));

        maliciousManager.attack();

        assertTrue(maliciousManager.reentered());
        assertTrue(maliciousManager.reentryReverted(), "reentrant withdraw call must revert");
        assertEq(address(lock).balance, 0, "full balance should only be withdrawn once");
    }

    // ---- burn: stranger cannot ----

    function test_StrangerCannotBurn() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(bob);
        vm.expectRevert(AlanaLockPro.NotOwnerOrApproved.selector);
        lock.burn(tokenId);
    }

    // ---- fuzz: funds accounting + supply cap invariants ----

    function testFuzz_PurchaseAccountingInvariants(uint8 buyerSeed, uint8 numPurchases) public {
        numPurchases = uint8(bound(numPurchases, 0, 20));
        uint256 expectedBalance;
        uint256 expectedSupply;

        for (uint256 i = 0; i < numPurchases; i++) {
            address buyer = address(uint160(uint256(keccak256(abi.encode(buyerSeed, i % 5)))));
            vm.deal(buyer, PRICE);

            bool wasNewHolder = lock.totalKeys(buyer) == 0;
            if (wasNewHolder && expectedSupply >= CAP) {
                vm.prank(buyer);
                vm.expectRevert(AlanaLockPro.LockSoldOut.selector);
                lock.purchase{value: PRICE}(buyer, 0, PRICE, address(0));
                continue;
            }

            vm.prank(buyer);
            lock.purchase{value: PRICE}(buyer, 0, PRICE, address(0));
            expectedBalance += PRICE;
            if (wasNewHolder) expectedSupply += 1;
        }

        assertEq(address(lock).balance, expectedBalance);
        assertEq(lock.totalSupply(), expectedSupply);
        assertLe(lock.totalSupply(), CAP);
    }

    // ---- burnReducesSupply ----

    function test_DefaultBurnFreesSlotWithoutReducingCap() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(alice);
        lock.burn(tokenId);

        assertEq(lock.maxKeys(), CAP, "default behavior must never touch maxKeys");
        assertEq(lock.totalSupply(), 0);
    }

    function test_BurnReducesSupplyWhenEnabled() public {
        AlanaLockPro scarceLock =
            AlanaLockPro(_createLockWithBurnReducesSupply("Scarce", "SCARCE", PRICE, 10, lockManager));

        vm.prank(alice);
        scarceLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = scarceLock.tokenOfOwnerByIndex(alice, 0);
        assertEq(scarceLock.maxKeys(), 10);

        vm.prank(alice);
        scarceLock.burn(tokenId);

        assertEq(scarceLock.maxKeys(), 9, "burning must permanently shrink the cap");
        assertEq(scarceLock.totalSupply(), 0);

        // The edition is now capped at 9 forever, not reopened to a new buyer at slot 10.
        vm.prank(bob);
        scarceLock.purchase{value: PRICE}(bob, 0, PRICE, address(0));
        assertEq(scarceLock.totalSupply(), 1);
        assertEq(scarceLock.maxKeys(), 9);
    }

    function test_OnlyManagerCanSetBurnReducesSupply() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.setBurnReducesSupply(true);
    }

    // ---- Refunds (cancelAndRefund / expireAndRefundFor) ----

    function test_CancelAndRefundProratesByTimeRemaining() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.warp(block.timestamp + DURATION / 2);

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lock.cancelAndRefund(tokenId);

        assertApproxEqAbs(alice.balance - balanceBefore, PRICE / 2, 1e12);
        assertEq(lock.totalSupply(), 0);
        assertFalse(lock.getHasValidKey(alice));
    }

    function test_CancelAndRefundAppliesPenaltyBps() public {
        vm.prank(lockManager);
        lock.setRefundPenaltyBps(1000); // 10%

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lock.cancelAndRefund(tokenId);

        assertApproxEqAbs(alice.balance - balanceBefore, (PRICE * 9000) / 10000, 1e12);
    }

    function test_CancelAndRefundRevertsOnExpiredKey() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.warp(block.timestamp + DURATION + 1);

        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.KeyAlreadyExpired.selector);
        lock.cancelAndRefund(tokenId);
    }

    function test_CancelAndRefundRevertsOnGrantedFreeKey() public {
        address[] memory recipients = new address[](1);
        recipients[0] = alice;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + DURATION;

        vm.prank(lockManager);
        lock.grantKeys(recipients, expirations);
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.NothingToRefund.selector);
        lock.cancelAndRefund(tokenId);
    }

    function test_CancelAndRefundRevertsForStranger() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(bob);
        vm.expectRevert(AlanaLockPro.NotOwnerOrApproved.selector);
        lock.cancelAndRefund(tokenId);
    }

    function test_CancelAndRefundRevertsIfLockBalanceInsufficient() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(lockManager);
        lock.withdraw(address(0), payable(lockManager), 0);

        vm.prank(alice);
        vm.expectRevert();
        lock.cancelAndRefund(tokenId);

        assertTrue(lock.getHasValidKey(alice));
    }

    function test_LifetimeKeyRefundRevertsWhenWindowIsZero() public {
        AlanaLockPro lifetimeLock =
            AlanaLockPro(_createLock("Lifetime", "LIFE", PRICE, 0, CAP, 1, lockManager, false, address(0)));

        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lifetimeLock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.RefundWindowClosed.selector);
        lifetimeLock.cancelAndRefund(tokenId);
    }

    function test_LifetimeKeyRefundSucceedsWithinWindow() public {
        AlanaLockPro lifetimeLock =
            AlanaLockPro(_createLock("Lifetime", "LIFE", PRICE, 0, CAP, 1, lockManager, false, address(0)));

        vm.prank(lockManager);
        lifetimeLock.setLifetimeRefundWindowSeconds(1 days);

        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lifetimeLock.tokenOfOwnerByIndex(alice, 0);

        vm.warp(block.timestamp + 12 hours);

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lifetimeLock.cancelAndRefund(tokenId);

        assertEq(alice.balance - balanceBefore, PRICE);
        assertFalse(lifetimeLock.getHasValidKey(alice));
    }

    function test_LifetimeKeyRefundRevertsAfterWindowCloses() public {
        AlanaLockPro lifetimeLock =
            AlanaLockPro(_createLock("Lifetime", "LIFE", PRICE, 0, CAP, 1, lockManager, false, address(0)));

        vm.prank(lockManager);
        lifetimeLock.setLifetimeRefundWindowSeconds(1 days);

        vm.prank(alice);
        lifetimeLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lifetimeLock.tokenOfOwnerByIndex(alice, 0);

        vm.warp(block.timestamp + 1 days + 1);

        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.RefundWindowClosed.selector);
        lifetimeLock.cancelAndRefund(tokenId);
    }

    function test_ExtendingResetsRefundBasisToLatestPurchaseOnly() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0)); // term 1

        vm.warp(block.timestamp + DURATION - 1 days);

        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, tokenId, PRICE, address(0)); // term 2, extend the same key

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lock.cancelAndRefund(tokenId);

        assertLe(alice.balance - balanceBefore, PRICE);
    }

    function test_OnlyManagerCanSetRefundPenaltyBps() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.setRefundPenaltyBps(500);
    }

    function test_SetRefundPenaltyBpsRevertsAboveMax() public {
        vm.prank(lockManager);
        vm.expectRevert(abi.encodeWithSelector(AlanaLockPro.InvalidBps.selector, 10001));
        lock.setRefundPenaltyBps(10001);
    }

    function test_OnlyManagerCanSetLifetimeRefundWindow() public {
        vm.prank(alice);
        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.setLifetimeRefundWindowSeconds(1 days);
    }

    function test_ExpireAndRefundForLetsManagerRefundArbitraryAmount() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        uint256 balanceBefore = alice.balance;
        vm.prank(lockManager);
        lock.expireAndRefundFor(tokenId, PRICE / 4);

        assertEq(alice.balance - balanceBefore, PRICE / 4);
        assertFalse(lock.getHasValidKey(alice));
    }

    function test_OnlyManagerCanCallExpireAndRefundFor() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(bob);
        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.expireAndRefundFor(tokenId, PRICE);
    }

    function test_CancelAndRefundRespectsBurnReducesSupply() public {
        AlanaLockPro scarceLock =
            AlanaLockPro(_createLockWithBurnReducesSupply("Scarce", "SCARCE", PRICE, 10, lockManager));

        vm.prank(alice);
        scarceLock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = scarceLock.tokenOfOwnerByIndex(alice, 0);

        vm.prank(alice);
        scarceLock.cancelAndRefund(tokenId);

        assertEq(scarceLock.maxKeys(), 9);
    }

    function test_PreviewRefundMatchesActualRefundForTimeLimitedKey() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 tokenId = lock.tokenOfOwnerByIndex(alice, 0);

        vm.warp(block.timestamp + DURATION / 4);

        (uint256 previewAmount, bool eligible) = lock.previewRefund(tokenId);
        assertTrue(eligible);

        uint256 balanceBefore = alice.balance;
        vm.prank(alice);
        lock.cancelAndRefund(tokenId);

        assertEq(alice.balance - balanceBefore, previewAmount);
    }

    function test_PreviewRefundIneligibleCases() public {
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));
        uint256 expiredTokenId = lock.tokenOfOwnerByIndex(alice, 0);
        vm.warp(block.timestamp + DURATION + 1);
        (uint256 amount1, bool eligible1) = lock.previewRefund(expiredTokenId);
        assertEq(amount1, 0);
        assertFalse(eligible1);

        address[] memory recipients = new address[](1);
        recipients[0] = bob;
        uint256[] memory expirations = new uint256[](1);
        expirations[0] = block.timestamp + DURATION;
        vm.prank(lockManager);
        lock.grantKeys(recipients, expirations);
        (uint256 amount2, bool eligible2) = lock.previewRefund(lock.tokenOfOwnerByIndex(bob, 0));
        assertEq(amount2, 0);
        assertFalse(eligible2);
    }

    function test_CancelAndRefundPaysOutInErc20WhenLockUsesOne() public {
        vm.prank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        vm.prank(alice);
        usdcLock.purchase(alice, 0, USDC_PRICE, address(0));
        uint256 tokenId = usdcLock.tokenOfOwnerByIndex(alice, 0);

        uint256 balanceBefore = usdc.balanceOf(alice);
        vm.prank(alice);
        usdcLock.cancelAndRefund(tokenId);

        assertApproxEqAbs(usdc.balanceOf(alice) - balanceBefore, USDC_PRICE, 1);
        assertEq(usdc.balanceOf(address(usdcLock)), 0);
    }

    function test_ReentrantCancelAndRefundCannotReenterPurchase() public {
        MaliciousRefundReentrantPro attacker = new MaliciousRefundReentrantPro(lock);
        vm.deal(address(attacker), 10 ether);

        attacker.buy{value: PRICE}();
        uint256 tokenId = lock.tokenOfOwnerByIndex(address(attacker), 0);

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
        lock.purchase{value: PRICE}(alice, 0, PRICE, referrer);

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

        assertEq(lock.referrerFeeBpsFor(makeAddr("otherReferrer")), 500);
    }

    function test_ReferrerOverrideTakesPrecedenceOverDefault() public {
        vm.startPrank(lockManager);
        lock.setDefaultReferrerFeeBps(500);
        lock.setReferrerFeeBps(referrer, 2000);
        vm.stopPrank();

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, referrer);

        assertEq(lock.referrerBalance(referrer), (PRICE * 2000) / 10000);
    }

    function test_SelfReferralDoesNotAccrueFee() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(500);

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, alice);

        assertEq(lock.referrerBalance(alice), 0);
        assertEq(lock.referrerReserve(), 0);
    }

    function test_NoReferrerMeansNoFee() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(500);

        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, address(0));

        assertEq(lock.referrerReserve(), 0);
    }

    function test_WithdrawReferrerFeesPaysAndZeroesBalance() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(500);
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, referrer);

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
        vm.expectRevert(AlanaLockPro.NoReferrerBalance.selector);
        lock.withdrawReferrerFees();
    }

    function test_ManagerWithdrawRespectsReferrerReserve() public {
        vm.prank(lockManager);
        lock.setDefaultReferrerFeeBps(1000);
        vm.prank(alice);
        lock.purchase{value: PRICE}(alice, 0, PRICE, referrer);

        uint256 fee = (PRICE * 1000) / 10000;

        vm.prank(lockManager);
        lock.withdraw(address(0), payable(lockManager), 0);

        assertEq(address(lock).balance, fee);
        vm.prank(referrer);
        lock.withdrawReferrerFees();
        assertEq(address(lock).balance, 0);
    }

    function test_OnlyManagerCanSetReferrerFees() public {
        vm.startPrank(alice);
        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.setDefaultReferrerFeeBps(500);

        vm.expectRevert(AlanaLockPro.NotLockManager.selector);
        lock.setReferrerFeeBps(referrer, 500);
        vm.stopPrank();
    }

    function test_SetDefaultReferrerFeeBpsRevertsAboveMax() public {
        vm.prank(lockManager);
        vm.expectRevert(abi.encodeWithSelector(AlanaLockPro.InvalidBps.selector, 10001));
        lock.setDefaultReferrerFeeBps(10001);
    }

    function test_SetReferrerFeeBpsRevertsAboveMax() public {
        vm.prank(lockManager);
        vm.expectRevert(abi.encodeWithSelector(AlanaLockPro.InvalidBps.selector, 10001));
        lock.setReferrerFeeBps(referrer, 10001);
    }

    function test_ReferrerFeePaysOutInErc20WhenLockUsesOne() public {
        vm.prank(lockManager);
        usdcLock.setDefaultReferrerFeeBps(500);

        vm.prank(alice);
        usdc.approve(address(usdcLock), USDC_PRICE);
        vm.prank(alice);
        usdcLock.purchase(alice, 0, USDC_PRICE, referrer);

        uint256 expectedFee = (USDC_PRICE * 500) / 10000;
        assertEq(usdcLock.referrerBalance(referrer), expectedFee);

        uint256 balanceBefore = usdc.balanceOf(referrer);
        vm.prank(referrer);
        usdcLock.withdrawReferrerFees();
        assertEq(usdc.balanceOf(referrer) - balanceBefore, expectedFee);
    }
}
