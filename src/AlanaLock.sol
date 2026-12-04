// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC721/ERC721Upgradeable.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title AlanaLock
/// @notice A single membership "lock": an ERC-721 key that is valid until it expires.
/// @dev Deployed as an EIP-1167 minimal proxy clone of this implementation by AlanaFactory.
///      One key per address: buying again extends the existing key instead of minting a new one.
///      `transferable`, "lifetime" (zero expiration duration), and `paymentToken` are
///      creator-chosen settings at creation time, not global behavior. There is no protocol fee,
///      no global metadata fallback, and no external price hook — `keyPrice` is the only input to
///      what a buyer pays, in whichever currency the lock was created with.
contract AlanaLock is Initializable, ERC721Upgradeable, ReentrancyGuardTransient {
    using SafeERC20 for IERC20;

    uint256 public constant LIFETIME = type(uint256).max;

    mapping(address => bool) public isLockManager;
    address[] public lockManagers;
    uint256 public keyPrice;
    uint256 public expirationDuration; // 0 means keys never expire (lifetime membership)
    uint256 public maxKeys;
    uint256 public totalSupply;
    bool public transferable;
    address public paymentToken; // address(0) = native ETH; otherwise an ERC-20 (e.g. USDC)
    bool public salesPaused;
    // false (default): burning frees a slot for someone else to buy — right for memberships,
    // where a seat should reopen when a member leaves. true: burning permanently shrinks
    // maxKeys by one — right for limited-edition products, where destroying a unit should
    // shrink the edition, not quietly let a new one take its place.
    bool public burnReducesSupply;
    // Self-service cancelAndRefund withholds this fraction (0-10000 bps) of the computed refund —
    // 0 (default) means a full refund of the prorated amount.
    uint256 public refundPenaltyBps;
    // A lifetime key has no "time remaining" to prorate (see cancelAndRefund), so instead it gets
    // a flat cooling-off window: self-service refund is only available within this many seconds
    // of the purchase that made it a lifetime key. 0 (default) disables self-service refund for
    // lifetime keys entirely — a manager can still use expireAndRefundFor at their discretion.
    uint256 public lifetimeRefundWindowSeconds;
    // Referral fees (bps of keyPrice, paid out of the lock's own proceeds — the buyer still pays
    // exactly keyPrice). defaultReferrerFeeBps applies to any referrer without its own override;
    // referrerFeeBpsOverride/hasReferrerFeeOverride let a manager negotiate a different rate with
    // a specific partner (including 0, which needs the bool to distinguish from "no override").
    uint256 public defaultReferrerFeeBps;
    mapping(address => uint256) public referrerFeeBpsOverride;
    mapping(address => bool) public hasReferrerFeeOverride;
    // Accrued, not paid at purchase time — see cancelAndRefund-adjacent docs on withdrawReferrerFees
    // for why this is pull, not push. referrerReserve is the running total owed across all
    // referrers, so withdraw() can keep a manager from draining funds referrers haven't claimed yet.
    mapping(address => uint256) public referrerBalance;
    uint256 public referrerReserve;

    string private _baseTokenURI;
    uint256 private _nextTokenId;
    string private _lockName;
    string private _lockSymbol;

    mapping(address => uint256) public keyOf; // account => tokenId, 0 means no key ever issued
    mapping(uint256 => uint256) public keyExpirationTimestampForId; // tokenId => expiration (LIFETIME = never expires)
    // The following three track only the *most recent* purchase/extension for a token — enough
    // to prorate a refund against the term that purchase bought, not a full ledger of every
    // purchase ever made against this token. See cancelAndRefund for why this is safe even when
    // time rolled over from an earlier purchase, or a manager topped up time via grantKeys.
    mapping(uint256 => uint256) public pricePaidForId; // 0 if never purchased (e.g. grantKeys-only)
    mapping(uint256 => uint256) public purchaseTimestampForId;
    mapping(uint256 => uint256) public durationGrantedForId; // seconds added by that purchase

    event KeyPurchased(address indexed recipient, uint256 indexed tokenId, uint256 pricePaid, uint256 newExpiration);
    event KeyGranted(address indexed recipient, uint256 indexed tokenId, uint256 newExpiration);
    event KeyBurned(address indexed owner, uint256 indexed tokenId);
    event KeyPriceUpdated(uint256 oldPrice, uint256 newPrice);
    event BaseTokenURIUpdated(string newBaseTokenURI);
    event LockManagerAdded(address indexed manager);
    event LockManagerRemoved(address indexed manager);
    event Withdrawal(address indexed to, address indexed token, uint256 amount);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event SalesPausedUpdated(bool paused);
    event MaxKeysUpdated(uint256 oldMax, uint256 newMax);
    event ExpirationDurationUpdated(uint256 oldDuration, uint256 newDuration);
    event NameAndSymbolUpdated(string newName, string newSymbol);
    event BurnReducesSupplyUpdated(bool burnReducesSupply);
    event KeyRefunded(address indexed owner, uint256 indexed tokenId, uint256 refundAmount);
    event ManagerRefunded(address indexed owner, uint256 indexed tokenId, uint256 refundAmount);
    event RefundPenaltyUpdated(uint256 oldBps, uint256 newBps);
    event LifetimeRefundWindowUpdated(uint256 oldSeconds, uint256 newSeconds);
    event ReferrerFeeAccrued(address indexed referrer, address indexed recipient, uint256 amount);
    event ReferrerFeeWithdrawn(address indexed referrer, uint256 amount);
    event DefaultReferrerFeeUpdated(uint256 oldBps, uint256 newBps);
    event ReferrerFeeOverrideUpdated(address indexed referrer, uint256 bps);

    error NotLockManager();
    error ZeroAddress();
    error ZeroMaxKeys();
    error NoManagers();
    error AlreadyManager();
    error NotAManager();
    error CannotRemoveLastManager();
    error PriceMismatch(uint256 expected, uint256 actual);
    error InsufficientPayment(uint256 expected, uint256 sent);
    error UnexpectedNativePayment();
    error LockSoldOut();
    error ArrayLengthMismatch();
    error KeysAreNonTransferable();
    error RecipientAlreadyHasKey();
    error AlreadyLifetimeMember();
    error SalesPaused();
    error NotOwnerOrApproved();
    error NewMaxKeysBelowSupply(uint256 requested, uint256 currentSupply);
    error NothingToRefund();
    error RefundWindowClosed();
    error KeyAlreadyExpired();
    error InsufficientLockBalance(uint256 required, uint256 available);
    error InvalidBps(uint256 value);
    error NoReferrerBalance();

    modifier onlyLockManager() {
        if (!isLockManager[msg.sender]) revert NotLockManager();
        _;
    }

    constructor() {
        _disableInitializers();
    }

    /// @param managers Initial lock managers — at least one is required. Any manager may later
    ///        add or remove other managers (the last remaining manager cannot be removed, so a
    ///        lock can never end up with zero managers and permanently-stuck funds).
    /// @param expirationDuration Seconds a purchase adds to a key. Pass 0 for a lifetime
    ///        membership that never expires.
    /// @param transferable Whether keys may be sent to another address after purchase.
    /// @param paymentToken address(0) for native ETH, otherwise an ERC-20 token address
    ///        (e.g. USDC) that `keyPrice` is denominated in.
    struct InitParams {
        address[] managers;
        string name;
        string symbol;
        uint256 keyPrice;
        uint256 expirationDuration;
        uint256 maxKeys;
        string baseTokenURI;
        bool transferable;
        address paymentToken;
        bool burnReducesSupply;
    }

    function initialize(InitParams calldata params) external initializer {
        if (params.managers.length == 0) revert NoManagers();
        if (params.maxKeys == 0) revert ZeroMaxKeys();

        __ERC721_init(params.name, params.symbol);
        _lockName = params.name;
        _lockSymbol = params.symbol;

        for (uint256 i = 0; i < params.managers.length; i++) {
            address manager = params.managers[i];
            if (manager == address(0)) revert ZeroAddress();
            if (!isLockManager[manager]) {
                isLockManager[manager] = true;
                lockManagers.push(manager);
                emit LockManagerAdded(manager);
            }
        }

        keyPrice = params.keyPrice;
        expirationDuration = params.expirationDuration;
        maxKeys = params.maxKeys;
        _baseTokenURI = params.baseTokenURI;
        transferable = params.transferable;
        paymentToken = params.paymentToken;
        burnReducesSupply = params.burnReducesSupply;
    }

    /// @notice Buy or extend a membership key. Reverts if the live price has moved since the
    ///         caller last quoted it (`expectedPrice`), and reverts on any payment mismatch
    ///         rather than accepting or silently keeping an overpayment. Pays in native ETH if
    ///         `paymentToken == address(0)`, otherwise pulls `keyPrice` of `paymentToken` from
    ///         the caller via `transferFrom` — the caller must have approved this lock first.
    /// @param referrer Pass `address(0)` for no referrer. The buyer still pays exactly `keyPrice`
    ///        either way — a referral fee comes out of the lock's own proceeds, it's never added
    ///        on top. `referrer == recipient` (self-referral) is silently treated as no referrer
    ///        rather than reverting the purchase over it.
    function purchase(address recipient, uint256 expectedPrice, address referrer) external payable nonReentrant {
        if (salesPaused) revert SalesPaused();
        if (recipient == address(0)) revert ZeroAddress();
        if (expectedPrice != keyPrice) revert PriceMismatch(expectedPrice, keyPrice);

        if (paymentToken == address(0)) {
            if (msg.value != keyPrice) revert InsufficientPayment(keyPrice, msg.value);
        } else {
            if (msg.value != 0) revert UnexpectedNativePayment();
            IERC20(paymentToken).safeTransferFrom(msg.sender, address(this), keyPrice);
        }

        if (referrer != address(0) && referrer != recipient) {
            uint256 fee = (keyPrice * referrerFeeBpsFor(referrer)) / 10000;
            if (fee > 0) {
                referrerBalance[referrer] += fee;
                referrerReserve += fee;
                emit ReferrerFeeAccrued(referrer, recipient, fee);
            }
        }

        uint256 tokenId = keyOf[recipient];
        uint256 newExpiration;

        if (tokenId == 0) {
            if (totalSupply >= maxKeys) revert LockSoldOut();
            tokenId = ++_nextTokenId;
            totalSupply += 1;
            keyOf[recipient] = tokenId;
            newExpiration = expirationDuration == 0 ? LIFETIME : block.timestamp + expirationDuration;
            _safeMint(recipient, tokenId);
        } else {
            uint256 currentExpiration = keyExpirationTimestampForId[tokenId];
            if (currentExpiration == LIFETIME) revert AlreadyLifetimeMember();
            uint256 base = currentExpiration > block.timestamp ? currentExpiration : block.timestamp;
            newExpiration = expirationDuration == 0 ? LIFETIME : base + expirationDuration;
        }

        keyExpirationTimestampForId[tokenId] = newExpiration;
        pricePaidForId[tokenId] = keyPrice;
        purchaseTimestampForId[tokenId] = block.timestamp;
        durationGrantedForId[tokenId] = expirationDuration;
        emit KeyPurchased(recipient, tokenId, keyPrice, newExpiration);
    }

    /// @notice Lock-manager-granted keys, free of charge (e.g. migrating members from an old lock).
    function grantKeys(address[] calldata recipients, uint256[] calldata expirations)
        external
        nonReentrant
        onlyLockManager
    {
        if (recipients.length != expirations.length) revert ArrayLengthMismatch();

        for (uint256 i = 0; i < recipients.length; i++) {
            address recipient = recipients[i];
            if (recipient == address(0)) revert ZeroAddress();

            uint256 tokenId = keyOf[recipient];
            if (tokenId == 0) {
                if (totalSupply >= maxKeys) revert LockSoldOut();
                tokenId = ++_nextTokenId;
                totalSupply += 1;
                keyOf[recipient] = tokenId;
                _safeMint(recipient, tokenId);
            }

            keyExpirationTimestampForId[tokenId] = expirations[i];
            emit KeyGranted(recipient, tokenId, expirations[i]);
        }
    }

    function getHasValidKey(address account) public view returns (bool) {
        uint256 tokenId = keyOf[account];
        if (tokenId == 0) return false;
        return keyExpirationTimestampForId[tokenId] > block.timestamp;
    }

    /// @notice Convenience read for the UI: expiration timestamp of `account`'s key (0 if none,
    ///         `LIFETIME` if the membership never expires).
    function keyExpirationTimestampFor(address account) external view returns (uint256) {
        return keyExpirationTimestampForId[keyOf[account]];
    }

    function updateKeyPrice(uint256 newPrice) external onlyLockManager {
        emit KeyPriceUpdated(keyPrice, newPrice);
        keyPrice = newPrice;
    }

    function setBaseTokenURI(string calldata uri) external onlyLockManager {
        _baseTokenURI = uri;
        emit BaseTokenURIUpdated(uri);
    }

    function tokenURI(uint256 tokenId) public view override returns (string memory) {
        _requireOwned(tokenId);
        return string.concat(_baseTokenURI, Strings.toString(tokenId));
    }

    function name() public view override returns (string memory) {
        return _lockName;
    }

    function symbol() public view override returns (string memory) {
        return _lockSymbol;
    }

    function setNameAndSymbol(string calldata newName, string calldata newSymbol) external onlyLockManager {
        _lockName = newName;
        _lockSymbol = newSymbol;
        emit NameAndSymbolUpdated(newName, newSymbol);
    }

    /// @notice `newMax` can never drop below the keys already issued — existing members are never
    ///         retroactively invalidated by tightening the cap.
    function updateMaxKeys(uint256 newMax) external onlyLockManager {
        if (newMax < totalSupply) revert NewMaxKeysBelowSupply(newMax, totalSupply);
        emit MaxKeysUpdated(maxKeys, newMax);
        maxKeys = newMax;
    }

    /// @notice Applies to future purchases/extensions only — every key already issued keeps the
    ///         expiration it was already given.
    function updateExpirationDuration(uint256 newDuration) external onlyLockManager {
        emit ExpirationDurationUpdated(expirationDuration, newDuration);
        expirationDuration = newDuration;
    }

    function setSalesPaused(bool paused) external onlyLockManager {
        salesPaused = paused;
        emit SalesPausedUpdated(paused);
    }

    function setBurnReducesSupply(bool value) external onlyLockManager {
        burnReducesSupply = value;
        emit BurnReducesSupplyUpdated(value);
    }

    /// @notice Display-only: marketplaces like OpenSea call `owner()` to show a collection creator.
    ///         Grants no power — every privileged function here checks `isLockManager`, never this.
    ///         Change it by reordering `lockManagers`, not by a setter (none exists on purpose).
    function owner() external view returns (address) {
        return lockManagers[0];
    }

    function isOwner(address account) external view returns (bool) {
        return lockManagers[0] == account;
    }

    /// @notice Permanently destroys the caller's own key (or one they're approved for). Pays
    ///         nothing — a burn is not a refund. Works on soulbound locks: the `transferable`
    ///         check in `_update` only blocks transfers between two non-zero addresses, not burns.
    function burn(uint256 tokenId) external {
        address tokenOwner = _requireOwned(tokenId);
        if (!_isAuthorized(tokenOwner, msg.sender, tokenId)) revert NotOwnerOrApproved();
        _burnKey(tokenOwner, tokenId);
    }

    function setRefundPenaltyBps(uint256 bps) external onlyLockManager {
        if (bps > 10000) revert InvalidBps(bps);
        emit RefundPenaltyUpdated(refundPenaltyBps, bps);
        refundPenaltyBps = bps;
    }

    function setLifetimeRefundWindowSeconds(uint256 newWindowSeconds) external onlyLockManager {
        emit LifetimeRefundWindowUpdated(lifetimeRefundWindowSeconds, newWindowSeconds);
        lifetimeRefundWindowSeconds = newWindowSeconds;
    }

    /// @notice Read-only quote for `cancelAndRefund(tokenId)` — lets the frontend show the exact
    ///         amount (and whether it's even possible) before a member commits to a transaction,
    ///         instead of a revert being the first feedback. Mirrors `cancelAndRefund`'s branching
    ///         exactly, as booleans instead of reverts — keep the two in sync if either changes.
    function previewRefund(uint256 tokenId) external view returns (uint256 refundAmount, bool eligible) {
        uint256 pricePaid = pricePaidForId[tokenId];
        if (pricePaid == 0) return (0, false);

        uint256 expiration = keyExpirationTimestampForId[tokenId];
        if (expiration == LIFETIME) {
            if (lifetimeRefundWindowSeconds == 0) return (0, false);
            uint256 windowEnd = purchaseTimestampForId[tokenId] + lifetimeRefundWindowSeconds;
            if (block.timestamp > windowEnd) return (0, false);
            return ((pricePaid * (10000 - refundPenaltyBps)) / 10000, true);
        }

        if (block.timestamp >= expiration) return (0, false);
        uint256 timeRemaining = expiration - block.timestamp;
        uint256 duration = durationGrantedForId[tokenId];
        if (timeRemaining > duration) timeRemaining = duration;
        uint256 grossRefund = Math.mulDiv(pricePaid, timeRemaining, duration);
        return ((grossRefund * (10000 - refundPenaltyBps)) / 10000, true);
    }

    /// @notice The fee rate `referrer` earns, in bps of `keyPrice` — their own negotiated
    ///         override if one has been set, otherwise the lock's default rate.
    function referrerFeeBpsFor(address referrer) public view returns (uint256) {
        if (hasReferrerFeeOverride[referrer]) return referrerFeeBpsOverride[referrer];
        return defaultReferrerFeeBps;
    }

    function setDefaultReferrerFeeBps(uint256 bps) external onlyLockManager {
        if (bps > 10000) revert InvalidBps(bps);
        emit DefaultReferrerFeeUpdated(defaultReferrerFeeBps, bps);
        defaultReferrerFeeBps = bps;
    }

    /// @notice Negotiate a specific rate for one referrer (e.g. a larger partner), overriding
    ///         `defaultReferrerFeeBps` for them specifically — including down to 0, which is why
    ///         this needs `hasReferrerFeeOverride` rather than just treating `0` as "no override".
    function setReferrerFeeBps(address referrer, uint256 bps) external onlyLockManager {
        if (referrer == address(0)) revert ZeroAddress();
        if (bps > 10000) revert InvalidBps(bps);
        hasReferrerFeeOverride[referrer] = true;
        referrerFeeBpsOverride[referrer] = bps;
        emit ReferrerFeeOverrideUpdated(referrer, bps);
    }

    /// @notice Pays the caller their own accrued referral fees. Pull, not push: fees are credited
    ///         to `referrerBalance` at purchase time (see `purchase`) rather than paid out
    ///         immediately, so a broken or malicious referrer contract can only ever block its own
    ///         withdrawal, never brick someone else's purchase that happens to reference it.
    function withdrawReferrerFees() external nonReentrant {
        uint256 amount = referrerBalance[msg.sender];
        if (amount == 0) revert NoReferrerBalance();
        referrerBalance[msg.sender] = 0;
        referrerReserve -= amount;
        _payOut(payable(msg.sender), amount);
        emit ReferrerFeeWithdrawn(msg.sender, amount);
    }

    /// @notice Self-service cancel: burns the caller's key and refunds part of what they paid for
    ///         its current term, prorated by how much of that term remains (minus
    ///         `refundPenaltyBps`). A lifetime key has no "time remaining" to prorate, so it uses
    ///         `lifetimeRefundWindowSeconds` instead — see DESIGN.md for the policy this
    ///         implements. Reverts rather than partially paying if the lock's own balance can't
    ///         cover the computed amount, so a manager withdrawing funds can never silently leave
    ///         a pending refund unpayable.
    /// @dev "Prorated by how much of that term remains" is capped at `durationGrantedForId` (the
    ///      most recent purchase's own contribution), not the full time left on the key — so time
    ///      rolled over from an earlier purchase, or topped up for free via grantKeys, is never
    ///      counted as refundable. This bounds the refund at `pricePaidForId` and is simpler than
    ///      tracking a full ledger of every purchase ever made against a token.
    function cancelAndRefund(uint256 tokenId) external nonReentrant {
        address tokenOwner = _requireOwned(tokenId);
        if (!_isAuthorized(tokenOwner, msg.sender, tokenId)) revert NotOwnerOrApproved();

        uint256 pricePaid = pricePaidForId[tokenId];
        if (pricePaid == 0) revert NothingToRefund();

        uint256 expiration = keyExpirationTimestampForId[tokenId];
        uint256 refundAmount;

        if (expiration == LIFETIME) {
            uint256 windowEnd = purchaseTimestampForId[tokenId] + lifetimeRefundWindowSeconds;
            if (lifetimeRefundWindowSeconds == 0 || block.timestamp > windowEnd) revert RefundWindowClosed();
            refundAmount = (pricePaid * (10000 - refundPenaltyBps)) / 10000;
        } else {
            if (block.timestamp >= expiration) revert KeyAlreadyExpired();
            uint256 timeRemaining = expiration - block.timestamp;
            uint256 duration = durationGrantedForId[tokenId];
            if (timeRemaining > duration) timeRemaining = duration;
            uint256 grossRefund = Math.mulDiv(pricePaid, timeRemaining, duration);
            refundAmount = (grossRefund * (10000 - refundPenaltyBps)) / 10000;
        }

        _burnKey(tokenOwner, tokenId);
        if (refundAmount > 0) _payOut(payable(tokenOwner), refundAmount);
        emit KeyRefunded(tokenOwner, tokenId, refundAmount);
    }

    /// @notice Manager override: cancels `tokenId` and pays `refundAmount` of the manager's
    ///         choosing — not the self-service formula — e.g. a goodwill refund outside the
    ///         normal window, or for a key that was never purchased (granted for free).
    function expireAndRefundFor(uint256 tokenId, uint256 refundAmount) external onlyLockManager nonReentrant {
        address tokenOwner = _requireOwned(tokenId);
        _burnKey(tokenOwner, tokenId);
        if (refundAmount > 0) _payOut(payable(tokenOwner), refundAmount);
        emit ManagerRefunded(tokenOwner, tokenId, refundAmount);
    }

    function _payOut(address payable to, uint256 amount) private {
        if (paymentToken == address(0)) {
            uint256 balance = address(this).balance;
            if (amount > balance) revert InsufficientLockBalance(amount, balance);
            (bool success,) = to.call{value: amount}("");
            require(success, "refund transfer failed");
        } else {
            uint256 balance = IERC20(paymentToken).balanceOf(address(this));
            if (amount > balance) revert InsufficientLockBalance(amount, balance);
            IERC20(paymentToken).safeTransfer(to, amount);
        }
    }

    function _burnKey(address tokenOwner, uint256 tokenId) private {
        if (keyOf[tokenOwner] == tokenId) {
            keyOf[tokenOwner] = 0;
        }
        delete keyExpirationTimestampForId[tokenId];
        delete pricePaidForId[tokenId];
        delete purchaseTimestampForId[tokenId];
        delete durationGrantedForId[tokenId];
        totalSupply -= 1;
        _burn(tokenId);
        emit KeyBurned(tokenOwner, tokenId);

        if (burnReducesSupply) {
            emit MaxKeysUpdated(maxKeys, maxKeys - 1);
            maxKeys -= 1;
        }
    }

    function addLockManager(address newManager) external onlyLockManager {
        if (newManager == address(0)) revert ZeroAddress();
        if (isLockManager[newManager]) revert AlreadyManager();
        isLockManager[newManager] = true;
        lockManagers.push(newManager);
        emit LockManagerAdded(newManager);
    }

    /// @notice Reverts if `manager` is the lock's only remaining manager — a lock must always
    ///         keep at least one, or no one could ever call `withdraw`/`grantKeys`/etc. again.
    /// @dev Shifts remaining managers down to preserve order, rather than swap-and-pop — `owner()`
    ///      reads `lockManagers[0]`, and swap-and-pop would silently hand ownership to whichever
    ///      manager happened to be last in the array when manager 0 is removed.
    function removeLockManager(address manager) external onlyLockManager {
        if (!isLockManager[manager]) revert NotAManager();
        uint256 length = lockManagers.length;
        if (length == 1) revert CannotRemoveLastManager();

        isLockManager[manager] = false;
        address previousOwner = lockManagers[0];
        uint256 removedIndex = length;
        for (uint256 i = 0; i < length; i++) {
            if (lockManagers[i] == manager) {
                removedIndex = i;
                break;
            }
        }
        for (uint256 i = removedIndex; i < length - 1; i++) {
            lockManagers[i] = lockManagers[i + 1];
        }
        lockManagers.pop();
        emit LockManagerRemoved(manager);

        if (removedIndex == 0) {
            emit OwnershipTransferred(previousOwner, lockManagers[0]);
        }
    }

    function getLockManagers() external view returns (address[] memory) {
        return lockManagers;
    }

    /// @notice Withdraws `amount` of `tokenAddress` (address(0) for native ETH) to `recipient`.
    ///         `amount == 0` withdraws the full available balance — this also lets a manager
    ///         recover a stray token sent to the lock by mistake, not just `paymentToken`.
    ///         When `tokenAddress == paymentToken`, "available" excludes `referrerReserve` — the
    ///         balance accrued but not yet claimed via `withdrawReferrerFees` — so a manager can
    ///         never drain funds a referrer is owed (same anti-footgun as `cancelAndRefund`'s
    ///         `InsufficientLockBalance` check, just enforced by capping here instead of reverting,
    ///         consistent with how this function already caps rather than reverts on overdraw).
    function withdraw(address tokenAddress, address payable recipient, uint256 amount)
        external
        nonReentrant
        onlyLockManager
    {
        if (recipient == address(0)) revert ZeroAddress();

        if (tokenAddress == address(0)) {
            uint256 balance = address(this).balance;
            if (tokenAddress == paymentToken) {
                balance = balance > referrerReserve ? balance - referrerReserve : 0;
            }
            uint256 toSend = amount == 0 ? balance : amount;
            if (toSend > balance) toSend = balance;
            emit Withdrawal(recipient, tokenAddress, toSend);
            (bool success,) = recipient.call{value: toSend}("");
            require(success, "withdraw failed");
        } else {
            uint256 balance = IERC20(tokenAddress).balanceOf(address(this));
            if (tokenAddress == paymentToken) {
                balance = balance > referrerReserve ? balance - referrerReserve : 0;
            }
            uint256 toSend = amount == 0 ? balance : amount;
            if (toSend > balance) toSend = balance;
            emit Withdrawal(recipient, tokenAddress, toSend);
            IERC20(tokenAddress).safeTransfer(recipient, toSend);
        }
    }

    /// @dev `keyOf` tracks one key per address, so a transfer must move that bookkeeping too and
    ///      is only allowed when the lock was created with `transferable = true` and the
    ///      recipient does not already hold a key.
    function _update(address to, uint256 tokenId, address auth) internal override returns (address) {
        address from = _ownerOf(tokenId);
        if (from != address(0) && to != address(0)) {
            if (!transferable) revert KeysAreNonTransferable();
            if (keyOf[to] != 0) revert RecipientAlreadyHasKey();
            keyOf[from] = 0;
            keyOf[to] = tokenId;
        }
        return super._update(to, tokenId, auth);
    }
}
