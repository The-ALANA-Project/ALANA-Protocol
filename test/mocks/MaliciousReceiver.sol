// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {AlanaLock} from "../../src/AlanaLock.sol";
import {AlanaLockPro} from "../../src/AlanaLockPro.sol";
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
        lock.purchase{value: msg.value}(address(this), lock.keyPrice(), address(0));
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        if (!reentered) {
            reentered = true;
            try lock.purchase{value: lock.keyPrice()}(address(this), lock.keyPrice(), address(0)) {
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
        lock.withdraw(address(0), payable(address(this)), 0);
    }

    receive() external payable {
        if (!reentered) {
            reentered = true;
            try lock.withdraw(address(0), payable(address(this)), 0) {
                reentryReverted = false;
            } catch {
                reentryReverted = true;
            }
        }
    }
}

/// @dev Pro-contract equivalent of `MaliciousPurchaseReentrant` — `purchase` takes an extra
///      `tokenIdToExtend` argument on `AlanaLockPro`.
contract MaliciousPurchaseReentrantPro is IERC721Receiver {
    AlanaLockPro public immutable lock;
    bool public reentered;
    bool public reentryReverted;

    constructor(AlanaLockPro _lock) {
        lock = _lock;
    }

    function attack() external payable {
        lock.purchase{value: msg.value}(address(this), 0, lock.keyPrice(), address(0));
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        if (!reentered) {
            reentered = true;
            try lock.purchase{value: lock.keyPrice()}(address(this), 0, lock.keyPrice(), address(0)) {
                reentryReverted = false;
            } catch {
                reentryReverted = true;
            }
        }
        return IERC721Receiver.onERC721Received.selector;
    }

    receive() external payable {}
}

/// @dev Attempts to re-enter `purchase` (a different nonReentrant-guarded function, sharing the
///      same lock) from within the native ETH `receive()` hook that fires during a
///      `cancelAndRefund` payout — proves the reentrancy guard is shared across functions, not
///      just within `cancelAndRefund` itself (which the burn-before-payout ordering would make
///      trivially safe against re-entering *itself* regardless of any guard).
contract MaliciousRefundReentrant is IERC721Receiver {
    AlanaLock public immutable lock;
    bool public reentered;
    bool public reentryReverted;

    constructor(AlanaLock _lock) {
        lock = _lock;
    }

    function buy() external payable {
        lock.purchase{value: msg.value}(address(this), lock.keyPrice(), address(0));
    }

    function cancel(uint256 tokenId) external {
        lock.cancelAndRefund(tokenId);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }

    receive() external payable {
        if (!reentered) {
            reentered = true;
            try lock.purchase{value: lock.keyPrice()}(address(this), lock.keyPrice(), address(0)) {
                reentryReverted = false;
            } catch {
                reentryReverted = true;
            }
        }
    }
}

/// @dev Pro-contract equivalent of `MaliciousRefundReentrant`.
contract MaliciousRefundReentrantPro is IERC721Receiver {
    AlanaLockPro public immutable lock;
    bool public reentered;
    bool public reentryReverted;

    constructor(AlanaLockPro _lock) {
        lock = _lock;
    }

    function buy() external payable {
        lock.purchase{value: msg.value}(address(this), 0, lock.keyPrice(), address(0));
    }

    function cancel(uint256 tokenId) external {
        lock.cancelAndRefund(tokenId);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }

    receive() external payable {
        if (!reentered) {
            reentered = true;
            try lock.purchase{value: lock.keyPrice()}(address(this), 0, lock.keyPrice(), address(0)) {
                reentryReverted = false;
            } catch {
                reentryReverted = true;
            }
        }
    }
}

/// @dev Pro-contract equivalent of `MaliciousWithdrawReentrant`.
contract MaliciousWithdrawReentrantPro {
    AlanaLockPro public immutable lock;
    bool public reentered;
    bool public reentryReverted;

    constructor(AlanaLockPro _lock) {
        lock = _lock;
    }

    function attack() external {
        lock.withdraw(address(0), payable(address(this)), 0);
    }

    receive() external payable {
        if (!reentered) {
            reentered = true;
            try lock.withdraw(address(0), payable(address(this)), 0) {
                reentryReverted = false;
            } catch {
                reentryReverted = true;
            }
        }
    }
}
