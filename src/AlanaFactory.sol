// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {AlanaLock} from "./AlanaLock.sol";
import {AlanaLockPro} from "./AlanaLockPro.sol";

/// @title AlanaFactory
/// @notice Deploys independent lock clones (EIP-1167) from one of two templates: `AlanaLock`
///         ("Lite" — one key per wallet, no enumeration, lowest gas) or `AlanaLockPro` ("Pro" —
///         multiple keys per wallet, enumeration, and the feature set other creators need). The
///         factory owner may only register templates and manage the payment-token allow-list — it
///         has no power over any lock once created: no fee, no metadata, no upgrade, no withdraw.
///         Removing a payment token from the allow-list never affects a lock that already
///         captured it at creation (see `AlanaLock.paymentToken` / `AlanaLockPro.paymentToken`,
///         set once and immutable).
///         Uses Ownable2Step so a future handoff to a Safe multisig is a safe two-step transfer
///         (transferOwnership, then the Safe calls acceptOwnership).
contract AlanaFactory is Ownable2Step {
    address public liteTemplate;
    address public proTemplate;
    mapping(address => bool) public allowedPaymentTokens;
    mapping(address => address) public implementationOf; // lock clone => implementation it was cloned from

    enum LockTier {
        Lite,
        Pro
    }

    event LiteTemplateRegistered(address indexed implementation);
    event ProTemplateRegistered(address indexed implementation);
    event PaymentTokenAdded(address indexed token);
    event PaymentTokenRemoved(address indexed token);
    event LockCreated(
        address indexed lock,
        address indexed creator,
        address indexed primaryManager,
        address implementation,
        LockTier tier
    );

    error NoTemplateRegistered();
    error PaymentTokenNotAllowed(address token);
    error ZeroAddress();
    error NoManagers();

    constructor(address initialOwner) Ownable(initialOwner) {}

    function registerLiteTemplate(address implementation) external onlyOwner {
        if (implementation == address(0)) revert ZeroAddress();
        liteTemplate = implementation;
        emit LiteTemplateRegistered(implementation);
    }

    function registerProTemplate(address implementation) external onlyOwner {
        if (implementation == address(0)) revert ZeroAddress();
        proTemplate = implementation;
        emit ProTemplateRegistered(implementation);
    }

    /// @notice Adds a token new locks may opt into at creation. Only affects locks created after
    ///         this call — existing locks keep whatever payment token they were created with.
    function addPaymentToken(address token) external onlyOwner {
        if (token == address(0)) revert ZeroAddress();
        allowedPaymentTokens[token] = true;
        emit PaymentTokenAdded(token);
    }

    /// @notice Removes a token from the allow-list for *future* `createLock` calls. Never affects
    ///         a lock that already captured this token as its `paymentToken`.
    function removePaymentToken(address token) external onlyOwner {
        allowedPaymentTokens[token] = false;
        emit PaymentTokenRemoved(token);
    }

    function _validatePaymentToken(address token) private view {
        if (token != address(0) && !allowedPaymentTokens[token]) revert PaymentTokenNotAllowed(token);
    }

    /// @param expirationDuration Seconds a purchase adds to a key; pass 0 for a lifetime
    ///        membership that never expires.
    /// @param transferable Whether keys on this lock may be sent to another address.
    /// @param paymentToken address(0) for native ETH, otherwise a token on `allowedPaymentTokens`.
    /// @param managers At least one lock manager is required; more can be added later by any
    ///        existing manager (see `AlanaLock.addLockManager`).
    struct CreateLiteLockParams {
        string name;
        string symbol;
        uint256 keyPrice;
        uint256 expirationDuration;
        uint256 maxKeys;
        string baseTokenURI;
        address[] managers;
        bool transferable;
        address paymentToken;
        bool burnReducesSupply;
    }

    /// @notice Anyone may create a lock; the factory does not gate membership creation.
    function createLiteLock(CreateLiteLockParams calldata params) external returns (address lock) {
        address template = liteTemplate;
        if (template == address(0)) revert NoTemplateRegistered();
        if (params.managers.length == 0) revert NoManagers();
        _validatePaymentToken(params.paymentToken);

        lock = Clones.clone(template);
        implementationOf[lock] = template;

        AlanaLock(lock).initialize(
            AlanaLock.InitParams({
                managers: params.managers,
                name: params.name,
                symbol: params.symbol,
                keyPrice: params.keyPrice,
                expirationDuration: params.expirationDuration,
                maxKeys: params.maxKeys,
                baseTokenURI: params.baseTokenURI,
                transferable: params.transferable,
                paymentToken: params.paymentToken,
                burnReducesSupply: params.burnReducesSupply
            })
        );

        emit LockCreated(lock, msg.sender, params.managers[0], template, LockTier.Lite);
    }

    /// @param maxKeysPerAddress How many keys a single wallet may hold; must be at least 1.
    struct CreateProLockParams {
        string name;
        string symbol;
        uint256 keyPrice;
        uint256 expirationDuration;
        uint256 maxKeys;
        uint256 maxKeysPerAddress;
        string baseTokenURI;
        address[] managers;
        bool transferable;
        address paymentToken;
        bool burnReducesSupply;
    }

    function createProLock(CreateProLockParams calldata params) external returns (address lock) {
        address template = proTemplate;
        if (template == address(0)) revert NoTemplateRegistered();
        if (params.managers.length == 0) revert NoManagers();
        _validatePaymentToken(params.paymentToken);

        lock = Clones.clone(template);
        implementationOf[lock] = template;

        AlanaLockPro(lock).initialize(
            AlanaLockPro.InitParams({
                managers: params.managers,
                name: params.name,
                symbol: params.symbol,
                keyPrice: params.keyPrice,
                expirationDuration: params.expirationDuration,
                maxKeys: params.maxKeys,
                maxKeysPerAddress: params.maxKeysPerAddress,
                baseTokenURI: params.baseTokenURI,
                transferable: params.transferable,
                paymentToken: params.paymentToken,
                burnReducesSupply: params.burnReducesSupply
            })
        );

        emit LockCreated(lock, msg.sender, params.managers[0], template, LockTier.Pro);
    }
}
