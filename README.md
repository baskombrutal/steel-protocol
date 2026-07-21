# STEEL

On-chain grid-mining lottery + veSTEEL staking on **Robinhood Chain** (chainId `4663`).

Every round, players deploy ETH onto a 5×5 grid. A provably-fair [drand](https://drand.love) beacon
picks the winning square — its backers split the round's pot, the protocol emits a fixed STEEL reward,
and a 1/625 roll can trigger the **motherlode** (STEEL + ETH). STEEL can be locked into **veSTEEL** to
earn a pro-rata share of protocol ETH revenue.

- 🌐 Live: https://steelrh.fun
- 𝕏: https://x.com/steeldotfun

## Deployed contracts (Robinhood Chain · 4663)

| Contract | Address | Explorer |
|---|---|---|
| STEEL token | `0x0AF77e27F535256965944E617a386570f5C0432a` | [verified](https://robinhoodchain.blockscout.com/address/0x0AF77e27F535256965944E617a386570f5C0432a?tab=contract) |
| SteelMineV2 (mine) | `0xB089d11432F219495A4278acd6446B7Faefa2bA6` | [verified](https://robinhoodchain.blockscout.com/address/0xB089d11432F219495A4278acd6446B7Faefa2bA6?tab=contract) |
| VeSteelV2 (staking) | `0xD5116ca699eD6CA186BC07f46B3c851D1A483aa2` | [explorer](https://robinhoodchain.blockscout.com/address/0xD5116ca699eD6CA186BC07f46B3c851D1A483aa2) |
| STEEL/ETH LP | `0x2d86d7329EEC64BBaD520631D6716a4fB41BD52a` | [explorer](https://robinhoodchain.blockscout.com/address/0x2d86d7329EEC64BBaD520631D6716a4fB41BD52a) |

> **Note on naming:** the token is `Steel` in this repo. On-chain it is deployed and verified under its
> legacy contract name **`VeinToken`** — identical logic, token name **Steel** / symbol **STEEL**.

## Architecture

- **`src/Steel.sol`** — fixed-supply ERC20. Hard cap **500,000 STEEL** enforced on every mint. The mine is
  the sole minter, and the minter is **permanently locked**. Holders can burn their own tokens. No transfer tax.
- **`src/SteelMineV2.sol`** — the round engine: bets, drand-based winner selection, auto-settle, auto-deploy,
  pot splitting, ETH pro-rata payout, and the motherlode.
- **`src/VeSteelV2.sol`** — MasterChef-style ETH accumulator. Lock STEEL → earn a pro-rata share of protocol
  ETH revenue; `lockBurn` permanently burns STEEL into a 4× weighted lock.

## Security model

- ✅ Provably-fair RNG (drand beacon) — winner = `uint256(randomness) % 25`.
- ✅ Supply capped at 500,000; enforced on-chain, minter permanently locked.
- ✅ No transfer tax; STEEL freely transferable/sellable.
- ✅ All contracts verified on the block explorer.

## Build & test

Requires [Foundry](https://book.getfoundry.sh/).

```bash
forge install foundry-rs/forge-std
forge install OpenZeppelin/openzeppelin-contracts
forge build
forge test
```

## License

[MIT](./LICENSE)
