// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AlanaLock} from "../../src/AlanaLock.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";

/// @dev Attempts to re-enter `purchase` from within the ERC-721 receive hook that fires during
///      `_safeMint`, to prove the lock's reentrancy guard blocks it.
contract MaliciousPurchaseReentrant is IERC721Receiver {
    AlanaLock public immutable lock;
    bool public reentered;
    bool public reentryReverted;

    constructor(AlanaLock _lock) {
        lock = _lock;
    }

    function attack() external payable {
        lock.purchase{value: msg.value}(address(this), lock.keyPrice());
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        if (!reentered) {
            reentered = true;
            try lock.purchase{value: lock.keyPrice()}(address(this), lock.keyPrice()) {
                reentryReverted = false;
            } catch {
                reentryReverted = true;
            }
        }
        return IERC721Receiver.onERC721Received.selector;
    }

    receive() external payable {}
}

/// @dev A lock manager contract that tries to re-enter `withdraw` from its own `receive()`, to
///      prove the lock's reentrancy guard blocks it.
contract MaliciousWithdrawReentrant {
    AlanaLock public immutable lock;
    bool public reentered;
    bool public reentryReverted;

    constructor(AlanaLock _lock) {
        lock = _lock;
    }

    function attack() external {
        lock.withdraw(payable(address(this)));
    }

    receive() external payable {
        if (!reentered) {
            reentered = true;
            try lock.withdraw(payable(address(this))) {
                reentryReverted = false;
            } catch {
                reentryReverted = true;
            }
        }
    }
}
