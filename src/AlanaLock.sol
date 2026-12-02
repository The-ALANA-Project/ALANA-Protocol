// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC721Upgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC721/ERC721Upgradeable.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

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

    string private _baseTokenURI;
    uint256 private _nextTokenId;

    mapping(address => uint256) public keyOf; // account => tokenId, 0 means no key ever issued
    mapping(uint256 => uint256) public keyExpirationTimestampForId; // tokenId => expiration (LIFETIME = never expires)

    event KeyPurchased(address indexed recipient, uint256 indexed tokenId, uint256 pricePaid, uint256 newExpiration);
    event KeyGranted(address indexed recipient, uint256 indexed tokenId, uint256 newExpiration);
    event KeyPriceUpdated(uint256 oldPrice, uint256 newPrice);
    event BaseTokenURIUpdated(string newBaseTokenURI);
    event LockManagerAdded(address indexed manager);
    event LockManagerRemoved(address indexed manager);
    event Withdrawal(address indexed to, address indexed token, uint256 amount);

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
    }

    function initialize(InitParams calldata params) external initializer {
        if (params.managers.length == 0) revert NoManagers();
        if (params.maxKeys == 0) revert ZeroMaxKeys();

        __ERC721_init(params.name, params.symbol);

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
    }

    /// @notice Buy or extend a membership key. Reverts if the live price has moved since the
    ///         caller last quoted it (`expectedPrice`), and reverts on any payment mismatch
    ///         rather than accepting or silently keeping an overpayment. Pays in native ETH if
    ///         `paymentToken == address(0)`, otherwise pulls `keyPrice` of `paymentToken` from
    ///         the caller via `transferFrom` — the caller must have approved this lock first.
    function purchase(address recipient, uint256 expectedPrice) external payable nonReentrant {
        if (recipient == address(0)) revert ZeroAddress();
        if (expectedPrice != keyPrice) revert PriceMismatch(expectedPrice, keyPrice);

        if (paymentToken == address(0)) {
            if (msg.value != keyPrice) revert InsufficientPayment(keyPrice, msg.value);
        } else {
            if (msg.value != 0) revert UnexpectedNativePayment();
            IERC20(paymentToken).safeTransferFrom(msg.sender, address(this), keyPrice);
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

    function addLockManager(address newManager) external onlyLockManager {
        if (newManager == address(0)) revert ZeroAddress();
        if (isLockManager[newManager]) revert AlreadyManager();
        isLockManager[newManager] = true;
        lockManagers.push(newManager);
        emit LockManagerAdded(newManager);
    }

    /// @notice Reverts if `manager` is the lock's only remaining manager — a lock must always
    ///         keep at least one, or no one could ever call `withdraw`/`grantKeys`/etc. again.
    function removeLockManager(address manager) external onlyLockManager {
        if (!isLockManager[manager]) revert NotAManager();
        if (lockManagers.length == 1) revert CannotRemoveLastManager();

        isLockManager[manager] = false;
        uint256 length = lockManagers.length;
        for (uint256 i = 0; i < length; i++) {
            if (lockManagers[i] == manager) {
                lockManagers[i] = lockManagers[length - 1];
                lockManagers.pop();
                break;
            }
        }
        emit LockManagerRemoved(manager);
    }

    function getLockManagers() external view returns (address[] memory) {
        return lockManagers;
    }

    function withdraw(address payable to) external nonReentrant onlyLockManager {
        if (to == address(0)) revert ZeroAddress();

        if (paymentToken == address(0)) {
            uint256 balance = address(this).balance;
            emit Withdrawal(to, paymentToken, balance);
            (bool success,) = to.call{value: balance}("");
            require(success, "withdraw failed");
        } else {
            uint256 balance = IERC20(paymentToken).balanceOf(address(this));
            emit Withdrawal(to, paymentToken, balance);
            IERC20(paymentToken).safeTransfer(to, balance);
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
