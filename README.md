# bloodmoney

A Bitcoin full node focused on Initial Block Download (IBD), written in [Blood](https://blood-lang.org).

## Status

MVP complete (`48/48` workspace tests passing on `blood 0.0.25`), live-tested on Bitcoin mainnet past block `704,900` with full `libsecp256k1` script validation (`verify_scripts=true`, `assumevalid=0`), sustaining `8,500` to `12,900+ tx/s` across 6-8 cores. See [PLAN.md](PLAN.md) for architecture details and [logs/README.md](logs/README.md) for mainnet benchmark history.

## Workspace layout

| Package | Role | Status |
|---|---|---|
| `wire/` | Pure Bitcoin codecs (`CompactSize`, `Header`, `Tx`, `Block`, `sha256d`, Merkle root + CVE-2012-2459) | Done |
| `bloodline/` | Consensus parameters (all 6 networks), PoW / retargeting / BIP94, `HeaderChain` + `trim_index()` + atomic `headers.bin` | Done |
| `bloodtest/` | RIPEMD-160, `libsecp256k1` FFI (ECDSA + lax DER + BIP340 Schnorr + BIP341 Taproot), Script VM (Legacy, P2SH, SegWit v0, Taproot v1, CLTV, CSV, DERSIG), block contextual rules, BIP325 Signet verification, 64-byte tx malleability check | Done |
| `written/` | Pruned generational UTXO store: byte-tracked hot RAM map + `WSEG0002` O(1) partitioned hash-indexed compressed `mmap_ro_fd` cold segments (read-v1/write-v2) + inline `<=34B` `ScriptBuf` + background streaming compaction with delta replay + atomic `MANIFEST` | Done |
| `badblood/` | Transactional `ChainState.connect_block`, `disconnect_tip`, `reorg_to_branch`, rolling `BlockUndo` log, 8-core `verify_script_batch`, typed `ChainEvent`s | Done |
| `veins/` | P2P v1 framing, Linux `epoll` multi-peer IBD, IPv4 DNS seed discovery, `$datadir/peers.txt` good-peer caching, 3s head-of-line hedging, 8-block parallel decode/precheck, cross-block script verification pipeline | Done |
| `node/` | CLI entry point (`btc.node.main`) with unified `BLOODMONEY_MEM_MB` budget and automatic `cores - 2` worker thread capping | Done |
| `newblood/` | In-RAM mempool (CPFP ancestor/descendant fee-rates, BIP125 RBF, bounded-RAM eviction, atomic `mempool.dat` persistence) | Done |
| `stone/` | Fee estimation + Stratum local IPC / SV2 template provider (post-IBD) | Future |

## Build and test

Requires Blood `0.0.25` (pinned in `workspace.blood`), Clang 18+, and `libsecp256k1.a` (e.g. from a local Bitcoin Core build).

```sh
export PATH="$HOME/.blood/bin:$PATH"
export BLOOD_CC=/usr/bin/clang-18
export LIBRARY_PATH=/path/to/libsecp256k1/lib

blood check
blood test
blood build --opt 3 btc.node.main -o target/bloodmoney
```

## Running IBD

### Mainnet full IBD

```sh
BLOODMONEY_CHAIN=mainnet \
BLOODMONEY_DNS_SEEDS=1 \
BLOODMONEY_MAX_PEERS=8 \
BLOODMONEY_MEM_MB=512 \
BLOODMONEY_DATADIR=/tmp/bloodmoney-data \
BLOODMONEY_PROGRESS_EVERY=100 \
./target/bloodmoney
```

### Environment variables

| Variable | Default | Description |
|---|---|---|
| `BLOODMONEY_CHAIN` | `signet` | Network: `mainnet`, `testnet3`, `testnet4`, `testnet5`, `signet`, `regtest` |
| `BLOODMONEY_PEER` / `BLOODMONEY_PEERS` | unset | Comma/space-separated `ip:port` peers (tried before cached/DNS peers) |
| `BLOODMONEY_DNS_SEEDS` | `0` | Set `1` to resolve IPv4 DNS seed peers |
| `BLOODMONEY_MAX_PEERS` | `4` | Target number of concurrent peers |
| `BLOODMONEY_MEM_MB` | `1024` | Unified RAM budget (80% byte-tracked `utxo.hot`, 20% byte-budgeted `raw_reorder` clamped to 32-256 MiB) |
| `BLOODMONEY_THREADS` | auto (`cores - 2`) | Worker thread cap (also respects `BLOOD_THREADS`) |
| `BLOODMONEY_DATADIR` | `bloodmoney_data` | Data directory (`headers.bin`, `peers.txt`, `utxo/`, optional `blocks/`) |
| `BLOODMONEY_ARCHIVE` | `0` | Set `1` to persist Core-format 128 MiB `blocks/blkNNNNN.dat` + `block_index.bin` and serve `getdata` |
| `BLOODMONEY_FOLLOW` | `0` | Set `1` to stay connected after IBD, following live tip blocks and handling automatic reorgs |
| `BLOODMONEY_ASSUMEVALID` | `0` | Set `1` to skip script verification (verify_scripts=false) |
| `BLOODMONEY_HEADERS_ONLY` | `0` | Set `1` to sync headers only |
| `BLOODMONEY_PROGRESS_EVERY` | `1000` | Progress log interval in blocks |
| `BLOODMONEY_HOT_LIMIT` | unset | Optional entry-count override for `utxo.hot` (disables byte-budget mode) |
| `BLOODMONEY_BATCH_WINDOW` | `0` (auto) | Optional fixed per-peer in-flight block window override |
