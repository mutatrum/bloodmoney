# bloodmoney

A Bitcoin full node focused on Initial Block Download (IBD), written in [Blood](https://blood-lang.org).

## Status

Full IBD, archival, mempool, Stratum Local mining, and Electrum 1.4 node (`66/66` workspace tests passing on `blood 0.0.25`), live-validated on Bitcoin mainnet from **genesis to tip (`981,752`)** (`160.9M` live UTXOs compacted into a single **12.0 GB** `WSEG0004` segment) with full `libsecp256k1` script validation (`verify_scripts=true`, `assumevalid=0`), sustaining `12,000` to `25,000+ tx/s` across 6 cores (~80% of CPU cycles inside `libsecp256k1` per `perf`), plus live `testnet5` Stratum Local mining and Sparrow Wallet Electrum 1.4 serving on Raspberry Pi 5 (`aarch64`). See [PLAN.md](PLAN.md) for architecture details and [logs/README.md](logs/README.md) for mainnet benchmark history.

## Architecture

`bloodmoney` uses a custom Blood-native **single-owner staged pipeline + generational `mmap` LSM storage engine**, borrowing Bitcoin Core's consensus rules and encoding tricks without Core's `cs_main` lock + LevelDB or libbitcoin's monolithic DB/actor framework:

- **Pure consensus core via Blood static services (`needs` / `provide`)**: `wire`, `bloodline`, and `bloodtest` declare zero I/O. `Coins` and `Sigs` are resolved statically at compile time, so the exact same node code runs deterministically in tests over `SimNet` + `MemFs` with zero dynamic dispatch.
- **Staged ownership pipeline (no global `cs_main` lock)**: each mutable state (`HeaderChain`, P2P download scheduler, `ChainState`, `ShIndex`) has a single owner. Parallelism (`par_map` / `fork`) is strictly for pure or read-only stages: 8-block parallel P2P decode + Zstd + tx prechecks, 8-block parallel cold UTXO prefetching, pipelined `libsecp256k1` script verification, and background compactions.
- **Custom generational `mmap` LSM storage (zero LevelDB/RocksDB)**:
  - **UTXOs (`WSEG0004`)**: byte-tracked hot RAM map + immutable `mmap_ro_fd` partitioned open-addressed hash-indexed cold segments (per-txid grouped records, Core `CompressAmount` + compressed scripts, in-RAM spent bitsets + Bloom filters, constant-RAM background streaming compaction; **12.0 GB** for `160.9M` live mainnet UTXOs).
  - **Blocks & Electrum (`SHSEG003`)**: Core-compatible `blkNNNNN.dat` with transparent per-block pure-Blood Zstd framing (`BLOODMONEY_ARCHIVE_ZSTD`, toggleable live), paired with a 64-partition constant-RAM streaming scripthash index (`block_spans.bin` binary search, zero `tx_locs` table), or **pruned + indexed** mode with Neutrino-style on-demand P2P fetches, era-matched decoy blocks, and a sparse Zstd disk cache.
- **In-process services on one `epoll` loop**: mempool (`newblood`), native `bip-stratum-local` mining (`stone`), and Electrum 1.4 JSON-RPC (`veins`) read `ChainState` directly in-process with zero RPC polling or external indexer daemon.
- **Opinionated IBD auto-tuning with steady-state tip down-tuning**: auto-sizes RAM to `25%` of Linux `MemAvailable` (`128..32768` MiB) with dynamic pressure throttling, auto-scales IBD peers (`8 -> 16`) from `raw_reorder` fill with 1-block unproven-peer probing and 60s slow-peer rotation, then re-tunes down to lean steady-state limits (`8` peers, `32` MiB `utxo.hot`, `100k` `shindex.hot`) upon reaching tip.

## Node modes & storage

Two independent toggles (`BLOODMONEY_ARCHIVE` and `BLOODMONEY_ELECTRUM_TCP`) define four node roles. `BLOODMONEY_LOAD_UTXO` (AssumeUTXO) is an orthogonal fast-start accelerator that streams a Bitcoin Core `utxo.dat` snapshot (file or stdin pipe `-`) directly into `WSEG0004` on top of any mode.

| Mode | Role | Flags | Mainnet Disk | On Disk | Mining / Live / BIP152 | Electrum (Sparrow) |
|---|---|---|---|---|---|---|
| **1. Pruned** *(default)* | Minimal mining / validating node | `ARCHIVE=0`, no Electrum | **~12 GiB** | `headers.bin`, `utxo/` (`WSEG0004`), `undo.bin` (32 blks) | Yes | Off |
| **2. Pruned + Electrum** | Personal wallet + mining node | `ARCHIVE=0`, `ELECTRUM_TCP` | **~65 GiB** | Mode 1 + `shindex/` (`SHSEG003`) + sparse Zstd `blocks/` cache | Yes | Full history (on-demand P2P + decoys) |
| **3. Archival** | Pure block seeder / archival relay | `ARCHIVE=1`, no Electrum | **~600 GiB** | Mode 1 + full Zstd `blocks/` | Yes + serves `getdata` | Off |
| **4. Archival + Electrum** | Full sovereign node | `ARCHIVE=1`, `ELECTRUM_TCP` | **~660 GiB** | Mode 1 + full Zstd `blocks/` + `shindex/` | Yes + serves `getdata` | Full history (100% local, zero P2P) |

## Workspace layout

| Package | Role | Status |
|---|---|---|
| `wire/` | Pure Bitcoin codecs (`CompactSize`, `Header`, `Tx`, `Block`, `sha256d`, Merkle root + CVE-2012-2459) | Done |
| `bloodline/` | Consensus parameters (all 6 networks), PoW / retargeting / BIP94, `HeaderChain` + `trim_index()` + atomic `headers.bin` | Done |
| `bloodtest/` | RIPEMD-160, `libsecp256k1` FFI (ECDSA + lax DER + BIP340 Schnorr + BIP341 Taproot), Script VM (Legacy, P2SH, SegWit v0, Taproot v1 + BIP342 weight budget & `OP_SUCCESSx`, CLTV, CSV, DERSIG), block contextual rules, BIP325 Signet verification, 64-byte tx malleability check | Done |
| `bloodbank/` | Pruned generational UTXO store: byte-tracked hot RAM map + `WSEG0004` per-txid grouped O(1) partitioned hash-indexed `mmap_ro_fd` cold segments (`base_slot` + Bitcoin Core `CompressAmount` + compressed scripts + exact `written_txs` hash sizing + in-RAM non-base Bloom filters + `ReadMap.advise`) + background streaming compaction with delta replay + `compact_all` + per-block Zstd `BlockArchive` + disk-backed `SHSEG003` `ShIndex` (`block_spans.bin` binary search, zero `tx_locs.bin`) | Done |
| `pulse/` | Transactional `ChainState.connect_block`, `disconnect_tip`, `reorg_to_branch`, rolling `BlockUndo` log, 8-core `verify_script_batch`, typed `ChainEvent`s | Done |
| `veins/` | P2P v1 framing, Linux `epoll` multi-peer IBD, IPv4 DNS seed discovery, `$datadir/peers.txt` good-peer caching, 3s head-of-line hedging, 8-block parallel decode/precheck, cross-block script verification pipeline, dynamic Linux `MemAvailable` pressure throttling, live tip-following + tx relay + built-in Electrum 1.4 JSON-RPC TCP server | Done |
| `newblood/` | In-RAM mempool (CPFP ancestor/descendant fee-rates, BIP125 RBF, bounded-RAM eviction, atomic `mempool.dat` persistence, confirmed-block fee estimator + `mempool.get_fee_histogram`) | Done |
| `stone/` | Block template builder (CPFP ancestor-package packing, BIP34, BIP113, BIP141 witness commitment) + native Stratum Local (`bip-stratum-local`, Cap'n Proto + High-Bit `PrefixSlicer`) server over TCP (`stratum-local://`) and Unix IPC (`stratum-local+unix://`) | Done |
| `node/` | CLI entry point (`btc.node.main`) with unified `BLOODMONEY_MEM_MB` budget, `cores - 2` worker capping, graceful `SIGINT`/`SIGTERM` flush, automatic tip compaction, and offline `BLOODMONEY_COMPACT=1` | Done |

## Build and test

Requires Blood `0.0.25` (pinned in `workspace.blood`), Clang 18+, and `libsecp256k1.a` (e.g. from a local Bitcoin Core build).

```sh
export PATH="$HOME/.blood/bin:$PATH"
export BLOOD_CC=/usr/bin/clang-18
export LIBRARY_PATH=/path/to/libsecp256k1/lib

blood check
blood test
blood build node --opt 3 --symbols -o target/bloodmoney
```

## Running IBD

### Mainnet full IBD

```sh
BLOODMONEY_CHAIN=mainnet \
BLOODMONEY_DNS_SEEDS=1 \
BLOODMONEY_MAX_PEERS=8 \
BLOODMONEY_DATADIR=/tmp/bloodmoney-data \
BLOODMONEY_PROGRESS_EVERY=100 \
BLOODMONEY_FOLLOW=1 \
./target/bloodmoney
```

### Environment variables

| Variable | Default | Description |
|---|---|---|
| `BLOODMONEY_CHAIN` | `signet` | Network: `mainnet`, `testnet3`, `testnet4`, `testnet5`, `signet`, `regtest` |
| `BLOODMONEY_PEER` / `BLOODMONEY_PEERS` | unset | Comma/space-separated `ip:port` peers (tried before cached/DNS peers) |
| `BLOODMONEY_DNS_SEEDS` | `0` | Set `1` to resolve IPv4 DNS seed peers |
| `BLOODMONEY_MAX_PEERS` | auto (`8 -> 16` IBD, `8` live) | Target concurrent peers (unset auto-scales up to 16 during IBD based on `raw_reorder` fill, then re-tunes to 8 at tip) |
| `BLOODMONEY_MEM_MB` | auto (25% `MemAvailable`, 128-32768 MiB) | Unified RAM budget (80% `utxo.hot` / 20% `raw_reorder`, or 60%/20%/20% with Electrum `shindex.hot`) |
| `BLOODMONEY_MEMPOOL_MB` | `min(300, BLOODMONEY_MEM_MB)` | Max RAM budget (MiB) for the in-RAM mempool in live follow mode |
| `BLOODMONEY_MIN_RELAY_FEERATE` | `100` (`0.1 sat/vB`) | Minimum mempool/relay fee rate in `sat/kvB` (matches Bitcoin Core v30 default) |
| `BLOODMONEY_THREADS` | auto (`cores - 2`) | Worker thread cap (also respects `BLOOD_THREADS`) |
| `BLOODMONEY_DATADIR` | `bloodmoney_data` | Data directory (`headers.bin`, `peers.txt`, `utxo/`, optional `blocks/` and `shindex/`) |
| `BLOODMONEY_ARCHIVE` | `0` | Set `1` to persist 128 MiB `blocks/blkNNNNN.dat` (Zstd-compressed by default) + `block_index.bin` and serve `getdata` |
| `BLOODMONEY_ARCHIVE_ZSTD` | `1` (when archive enabled) | Set `0` to write uncompressed Bitcoin Core-format `blkNNNNN.dat` instead of per-block `std.compress.zstd` (safe to toggle `0`/`1` at any time without re-syncing; raw and Zstd blocks coexist transparently) |
| `BLOODMONEY_FOLLOW` | `0` | Set `1` to stay connected after IBD, following live tip blocks and handling automatic reorgs |
| `BLOODMONEY_COMPACT` | `0` | Set `1` to run offline full compaction into a single `WSEG0004` base segment and exit |
| `BLOODMONEY_DUMP_UTXO` | unset | Export live UTXO set to a Bitcoin Core-compatible `dumptxoutset` v2 (`utxo.dat`) file (printing `hash_serialized_3` and `MuHash3072`) and exit |
| `BLOODMONEY_LOAD_UTXO` | unset | Stream-import a Bitcoin Core `dumptxoutset` v2 (`utxo.dat`) file or `-` (stdin pipe) directly into `WSEG0004` on a fresh datadir, verify `hash_serialized_3` against hardcoded AssumeUTXO params, and sync only delta blocks to tip |
| `BLOODMONEY_LOAD_UTXO_UNSAFE` | `0` | Set `1` to allow `BLOODMONEY_LOAD_UTXO` with custom or regtest snapshots not in hardcoded AssumeUTXO params (still verifies header-chain membership) |
| `BLOODMONEY_STRATUM_TCP` | unset | Bind Stratum Local Direct Framed TCP listener (e.g. `127.0.0.1:3332`) in follow mode |
| `BLOODMONEY_STRATUM_UNIX` | unset | Bind Stratum Local Unix domain socket IPC path (e.g. `/tmp/bloodmoney-stratum.sock`) in follow mode |
| `BLOODMONEY_STRATUM_PAYOUT` | unset | Hex-encoded coinbase payout `scriptPubKey` for Stratum Local templates |
| `BLOODMONEY_ELECTRUM_TCP` | unset | Bind built-in Electrum 1.4 JSON-RPC TCP server (e.g. `0.0.0.0:50001`) in follow mode; enables `$datadir/shindex`. With `BLOODMONEY_ARCHIVE=0` (default), runs in **pruned + indexed** mode (~65 GB mainnet SSD) using on-demand P2P `getdata` + sparse Zstd `blocks/` cache; with `BLOODMONEY_ARCHIVE=1`, serves 100% locally from full Zstd `blocks/` (~615 GB) |
| `BLOODMONEY_ELECTRUM_DECOYS` | `2` (pruned) / `0` (archival) | Neutrino-style era-matched decoy block fetches per on-demand P2P historical block lookup in pruned + indexed Electrum mode |
| `BLOODMONEY_ELECTRUM_LOOKUP_LIMIT` | `5000` | Max confirmed txs per scripthash query (`0` = unlimited), protecting HDD reads and live latency on high-reuse addresses |
| `BLOODMONEY_ASSUMEVALID` | `0` | `0` = verify all scripts (default); `64-char block hash` = skip scripts up to that active-chain ancestor (Core style); `height` = skip scripts `<= height`; `1` = skip IBD scripts (live tip blocks always verify) |
| `BLOODMONEY_HEADERS_ONLY` | `0` | Set `1` to sync headers only |
| `BLOODMONEY_PROGRESS_EVERY` | `1000` | Progress log interval in blocks |
| `BLOODMONEY_HOT_LIMIT` | unset | Optional entry-count override for `utxo.hot` (disables byte-budget mode) |
| `BLOODMONEY_BATCH_WINDOW` | `0` (auto) | Optional fixed per-peer in-flight block window override |

## License

Licensed under the [MIT License](LICENSE).
