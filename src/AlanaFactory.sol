// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {AlanaLock} from "./AlanaLock.sol";

/// @title AlanaFactory
/// @notice Deploys independent AlanaLock clones (EIP-1167). The factory owner may only register
///         new lock templates and the USDC address new locks may optionally settle in — it has no
///         power over any lock once created: no fee, no metadata, no upgrade, no withdraw.
///         Changing the registered USDC address never affects locks that already captured a
///         payment token at creation (see `AlanaLock.paymentToken`, set once and immutable).
///         Uses Ownable2Step so a future handoff to a Safe multisig is a safe two-step transfer
///         (transferOwnership, then the Safe calls acceptOwnership).
contract AlanaFactory is Ownable2Step {
    address public currentTemplate;
    address public usdcToken; // address(0) until registered by the owner
    mapping(address => address) public implementationOf; // lock clone => implementation it was cloned from

    event TemplateRegistered(address indexed implementation);
    event UsdcTokenRegistered(address indexed token);
    event LockCreated(
        address indexed lock, address indexed creator, address indexed primaryManager, address implementation
    );

    error NoTemplateRegistered();
    error UsdcNotConfigured();
    error ZeroAddress();
    error NoManagers();

    constructor(address initialOwner) Ownable(initialOwner) {}

    function registerTemplate(address implementation) external onlyOwner {
        if (implementation == address(0)) revert ZeroAddress();
        currentTemplate = implementation;
        emit TemplateRegistered(implementation);
    }

    /// @notice Registers the USDC token address new locks may opt into at creation. Only affects
    ///         locks created after this call — existing locks keep whatever payment token they
    ///         were created with.
    function setUsdcToken(address token) external onlyOwner {
        if (token == address(0)) revert ZeroAddress();
        usdcToken = token;
        emit UsdcTokenRegistered(token);
    }

    /// @param expirationDuration Seconds a purchase adds to a key; pass 0 for a lifetime
    ///        membership that never expires.
    /// @param transferable Whether keys on this lock may be sent to another address.
    /// @param payInUsdc If true, the lock settles in the factory's currently registered USDC
    ///        token (reverts if none is registered) instead of native ETH. The creator picks the
    ///        currency; the factory does not pick it for them.
    /// @param managers At least one lock manager is required; more can be added later by any
    ///        existing manager (see `AlanaLock.addLockManager`).
    struct CreateLockParams {
        string name;
        string symbol;
        uint256 keyPrice;
        uint256 expirationDuration;
        uint256 maxKeys;
        string baseTokenURI;
        address[] managers;
        bool transferable;
        bool payInUsdc;
    }

    /// @notice Anyone may create a lock; the factory does not gate membership creation.
    function createLock(CreateLockParams calldata params) external returns (address lock) {
        address template = currentTemplate;
        if (template == address(0)) revert NoTemplateRegistered();
        if (params.managers.length == 0) revert NoManagers();

        address paymentToken = address(0);
        if (params.payInUsdc) {
            paymentToken = usdcToken;
            if (paymentToken == address(0)) revert UsdcNotConfigured();
        }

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
                paymentToken: paymentToken
            })
        );

        emit LockCreated(lock, msg.sender, params.managers[0], template);
    }
}
