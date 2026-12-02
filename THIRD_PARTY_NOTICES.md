# Third-Party Notices

## Unlock Protocol

No source code from [unlock-protocol/unlock](https://github.com/unlock-protocol/unlock) is
copied into this repository. `AlanaLock` and `AlanaFactory` are original implementations of a
lock/key membership pattern conceptually inspired by Unlock Protocol's publicly documented
architecture (independently written, deliberately smaller in scope — see `DESIGN.md`).

If a later phase of this project does port actual Unlock source files, this notice must be
updated to carry Unlock's MIT license and copyright header for every file touched:

```
MIT License
Copyright (c) 2018-2026 Unlock Inc
```

## OpenZeppelin Contracts

This project depends on and links against:

- [`OpenZeppelin/openzeppelin-contracts`](https://github.com/OpenZeppelin/openzeppelin-contracts) (MIT License)
- [`OpenZeppelin/openzeppelin-contracts-upgradeable`](https://github.com/OpenZeppelin/openzeppelin-contracts-upgradeable) (MIT License)

Both are MIT licensed; their respective `LICENSE` files apply to the vendored code under `lib/`.

## Foundry

Built and tested with [Foundry](https://github.com/foundry-rs/foundry) (`forge`, `anvil`,
`cast`), Apache-2.0 / MIT dual-licensed.
