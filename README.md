# bloodmoney

An MVP Bitcoin full node focused on Initial Block Download (IBD), written in [Blood](https://blood-lang.org).

## Status

Early prototype. Slices 1 (`wire`) and 2 (`bloodline` + `veins` headers-only sync) are implemented and tested. See [PLAN.md](PLAN.md) for the architecture and roadmap.

## Workspace layout

| Package | Role | Status |
|---|---|---|
| `wire/` | Pure Bitcoin codecs (`CompactSize`, `Header`, `Tx`, `Block`, `sha256d`, Merkle root) | Done |
| `bloodline/` | Consensus parameters (all 6 networks), PoW / retargeting, `HeaderChain`, `Coins` service | In progress |
| `veins/` | P2P v1 framing, peer handshake, header sync (and later block download / reactor) | In progress |
| `node/` | CLI entry point (`btc.node.main`) | In progress |
| `bloodtest/` | Transaction, block contextual rules, RIPEMD-160, secp256k1/Schnorr, Script interpreter | Planned |
| `written/` | Pruned generational UTXO store (hot RAM/WAL + immutable `mmap_ro_fd` cold segments + spent bitset) | Planned |
| `badblood/` | Reorgs, undo log, fork resolution | Planned |
| `newblood/` | Mempool (post-IBD) | Future |
| `stone/` | Fee estimation / Stratum local IPC template provider (post-IBD) | Future |

## Build and test

Requires Blood `0.0.23` (pinned in `workspace.blood`) and a host Clang 16+ (set `BLOOD_CC` if another `clang` is first on `PATH`).

```sh
export PATH="$HOME/.blood/bin:$PATH"
export BLOOD_CC=/usr/bin/clang-18

blood check
blood lint
blood test
```

### Sync signet headers from a peer

```sh
BLOODMONEY_PEER=<signet-peer-ip>:38333 blood run btc.node.main
```
