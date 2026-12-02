// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Ownable2Step, Ownable} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {AlanaLock} from "./AlanaLock.sol";

/// @title AlanaFactory
/// @notice Deploys independent AlanaLock clones (EIP-1167). The factory owner may only register
///         new lock templates — it has no power over any lock once created: no fee, no metadata,
///         no upgrade, no withdraw. Uses Ownable2Step so a future handoff to a Safe multisig is
///         a safe two-step transfer (transferOwnership, then the Safe calls acceptOwnership).
contract AlanaFactory is Ownable2Step {
    address public currentTemplate;
    mapping(address => address) public implementationOf; // lock clone => implementation it was cloned from

    event TemplateRegistered(address indexed implementation);
    event LockCreated(
        address indexed lock, address indexed creator, address indexed lockManager, address implementation
    );

    error NoTemplateRegistered();
    error ZeroAddress();

    constructor(address initialOwner) Ownable(initialOwner) {}

    function registerTemplate(address implementation) external onlyOwner {
        if (implementation == address(0)) revert ZeroAddress();
        currentTemplate = implementation;
        emit TemplateRegistered(implementation);
    }

    /// @notice Anyone may create a lock; the factory does not gate membership creation.
    /// @param expirationDuration Seconds a purchase adds to a key; pass 0 for a lifetime
    ///        membership that never expires.
    /// @param transferable Whether keys on this lock may be sent to another address.
    function createLock(
        string calldata name,
        string calldata symbol,
        uint256 keyPrice,
        uint256 expirationDuration,
        uint256 maxKeys,
        string calldata baseTokenURI,
        address lockManager,
        bool transferable
    ) external returns (address lock) {
        address template = currentTemplate;
        if (template == address(0)) revert NoTemplateRegistered();

        lock = Clones.clone(template);
        implementationOf[lock] = template;

        AlanaLock(lock).initialize(
            lockManager, name, symbol, keyPrice, expirationDuration, maxKeys, baseTokenURI, transferable
        );

        emit LockCreated(lock, msg.sender, lockManager, template);
    }
}
