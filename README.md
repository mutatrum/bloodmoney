# bloodmoney

A Bitcoin full node focused on Initial Block Download (IBD), written in [Blood](https://blood-lang.org).

## Status

Full IBD, archival, Cluster Mempool, Stratum Local mining, Electrum 1.4, and Esplora / `mempool.space` frontend node (`96/96` workspace tests passing on `blood 0.0.30`, verified under `--asan`, `--release --guard=underflow`, VM coverage-guided `--fuzz`, and `SimFs` power-loss cut sweeps), live-validated on Bitcoin mainnet from **genesis to tip (`982,764+`)** (`165.7M` live UTXOs in **~11 to 13 GiB** `WSEG0005`, full archival + `SHSEG004` + `stats/` running live on both x86_64 and Raspberry Pi 5 `aarch64`), plus `1m 51s` cold-start AssumeUTXO import (`mainnet-965000-utxos.dat`) with automatic background `0 -> snapshot` verification & Phase 2 history backfill. See [PLAN.md](PLAN.md) for architecture details and [logs/README.md](logs/README.md) for mainnet benchmark history.

## Architecture

`bloodmoney` uses a custom Blood-native **single-owner staged pipeline + generational `mmap` LSM storage engine**, borrowing Bitcoin Core's consensus rules and encoding tricks without Core's `cs_main` lock + LevelDB or libbitcoin's monolithic DB/actor framework:

- **Pure consensus core via Blood static services (`needs` / `provide`)**: `wire`, `bloodline`, and `bloodtest` declare zero I/O. `Coins` and `Sigs` are resolved statically at compile time, so the exact same node code runs deterministically in tests over `SimNet` + `MemFs` with zero dynamic dispatch.
- **Staged ownership pipeline (no global `cs_main` lock)**: each mutable state (`HeaderChain`, P2P download scheduler, `ChainState`, `ShIndex`) has a single owner. Parallelism (`par_map` / `fork`) is strictly for pure or read-only stages: 16-block parallel P2P decode + Zstd + tx prechecks, 16-block parallel cold UTXO prefetching, pipelined `libsecp256k1` script verification, and background compactions.
- **Custom generational `mmap` LSM storage (zero LevelDB/RocksDB)**:
  - **UTXOs (`WSEG0005`)**: 64-sharded per-`txid` grouped hot RAM map + immutable `mmap_ro_fd` height-ordered partitioned open-addressed hash-indexed cold segments (Core `CompressAmount` + compressed scripts, in-RAM spent bitsets + Bloom filters, cancellable background streaming compaction, `FLUSH.wal` + `Fs.write_durable` power-loss atomicity; **~11 GiB** base for `165.7M` live mainnet UTXOs), plus an optional trailing 64-partition **`SHX`** live-UTXO scripthash index (**~1.75 GiB**) for O(1) `< 1 ms` live balance/UTXO queries with zero block reads.
  - **Blocks, Indexes & Explorer Stats (`BMB1` + `SHSEG004` + `stats/`)**: Core-compatible `blkNNNNN.dat` with selectable `BLOODMONEY_ARCHIVE_FORMAT=core|compact` (`BMB1` selective witness compression, ~23% smaller and 2.8x faster than raw Zstd), paired with dense radix-bucketed `SHSEG004` (`index/`: `tx_by_id` + `sh_to_txs`, ~73 GiB for full mainnet history, zero-Map k-way merge compaction), height-indexed `stats/` (`block_stats.bin` ~60 MiB + `tx_fees.bin` ~2.9 GiB for instant treemaps, 7-point `feeRange`, and reward stats back to genesis), or **pruned + indexed** mode with Neutrino-style on-demand P2P fetches and decoy blocks.
- **In-process services on one `epoll` loop**: Cluster Mempool (`newblood/cluster.blood`, O(K) chunk streaming, feerate-diagram RBF, opportunistic 1p1c, O(log N) eviction, 1,024-tx BIP152 `extra_txs`), native `bip-stratum-local` mining (`stone`, with deferred exact-weight template sealing), Electrum 1.4 JSON-RPC (`veins/electrum.blood`), and Esplora + `mempool.space` HTTP/1.1 + WebSocket backend (`veins/esplora.blood`, 500ms fast WS ticks, Goggles incremental deltas, `vin.prevout`, `script_to_asm`) read `ChainState` directly in-process with zero RPC polling or external database.
- **Opinionated IBD auto-tuning with steady-state tip down-tuning**: auto-sizes RAM to `33%` of Linux `MemAvailable` (`128..32768` MiB) with dynamic pressure throttling, auto-scales IBD peers (`8 -> 48`) with out-of-order disk staging, 1-block unproven-peer probing, and 30s slow-peer rotation, then re-tunes down to lean steady-state limits (`8` peers, `32` MiB `utxo.hot`, `100k` `shindex.hot`) upon reaching tip.

## Node modes & storage

Select a node role with **`BLOODMONEY_MODE`** (`pruned`, `wallet`, `indexed`, `archival`, or `explorer`). When unset, `bloodmoney` infers the mode automatically from `BLOODMONEY_ARCHIVE`, `BLOODMONEY_ELECTRUM_TCP` / `BLOODMONEY_HTTP_TCP`, and `BLOODMONEY_LOAD_UTXO`. `BLOODMONEY_LOAD_UTXO` (AssumeUTXO: file, stdin `-`, or `unix://` socket) streams a Bitcoin Core `utxo.dat` snapshot directly into `WSEG0005` (~2 minutes), verifying the hardcoded `hash_serialized_3` anchor.

| Mode (`BLOODMONEY_MODE`) | Role | Mainnet Disk | On Disk | `utxo.dat` Fast-Start | Electrum & Esplora |
|---|---|---|---|---|---|
| **`pruned`** *(default)* | Minimal validating / Stratum Local mining node | **~12 GiB** | `headers.bin`, `utxo/` (`WSEG0005`) | Native (~2 min) | Off |
| **`wallet`** | Fast-start live-UTXO wallet + mining node | **~14 GiB** | `pruned` + `WSEG0005` `SHX` (~1.75 GiB) | Native (~2 min) | `< 1 ms` live balances & UTXOs + mempool (no spent pre-history) |
| **`indexed`** | Personal full-history wallet + mining node | **~85 GiB** | `wallet` + `index/` (`SHSEG004`: `tx_by_id` + `sh_to_txs`) + sparse `blocks/` cache | Native (~2 min + bg backfill) | Full history (on-demand P2P + decoys) + `< 1 ms` live UTXOs |
| **`archival`** | Pure block seeder / archival relay | **~515 GiB** (`compact`) / **~720 GiB** (`core`) | `pruned` + full `blocks/` (`BMB1` or `core`) | Native (~2 min + bg backfill) | Off (serves P2P `getdata`) |
| **`explorer`** | Full sovereign node (`mempool-frontend` + Sparrow) | **~595 GiB** (`compact`) / **~800 GiB** (`core`) | `archival` + `WSEG0005` `SHX` + `index/` (`SHSEG004`) + `stats/` (`block_stats.bin` + `tx_fees.bin`) | Native (~2 min + bg backfill) | Full history (100% local) + `mempool.space` UI/WS + `< 1 ms` mega-address UTXOs |

*All 5 modes boot from a `utxo.dat` snapshot in ~2 minutes; `SNAPSHOT_PENDING` triggers throttled background `0 -> snapshot_height` verification (`utxo_bg/`) and automatic Phase 2 adoption of `blocks_bg/`, `index_bg/`, and `stats_bg/` into live storage.*

## Workspace layout

| Package | Role | Status |
|---|---|---|
| `wire/` | Pure Bitcoin codecs (`CompactSize`, `Header`, `Tx`, `Block`, `sha256d`, Merkle root + CVE-2012-2459) | Done |
| `bloodline/` | Consensus parameters (all 6 networks), PoW / retargeting / BIP94, `HeaderChain` + `trim_index()` + atomic `headers.bin` | Done |
| `bloodtest/` | RIPEMD-160, `libsecp256k1` FFI (ECDSA + lax DER + BIP340 Schnorr + BIP341 Taproot), Script VM (Legacy, P2SH, SegWit v0, Taproot v1 + BIP342 weight budget & `OP_SUCCESSx`, CLTV, CSV, DERSIG), block contextual rules, BIP325 Signet verification, 64-byte tx malleability check | Done |
| `bloodbank/` | Pruned generational UTXO store: 64-sharded per-`txid` grouped hot RAM map + `WSEG0005` height-ordered O(1) partitioned hash-indexed `mmap_ro_fd` cold segments (`base_slot` + Core `CompressAmount` + compressed scripts + optional trailing 64-partition `SHX` live-UTXO index + Bloom filters + 2-pass `madvise(MADV_WILLNEED)` / `MADV_PAGEOUT` + `FLUSH.wal` power-loss durability) + background streaming compaction + `compact_all` + `BMB1`/Core `BlockArchive` + disk-backed `SHSEG004` `ShIndex` (`index/`) + height-indexed `BlockStatsStore` (`stats/block_stats.bin` + `stats/tx_fees.bin`) | Done |
| `pulse/` | Transactional `ChainState.connect_block`, `connect_block_batch_parallel`, `disconnect_tip`, `reorg_to_branch`, rolling `BlockUndo` log, `stats/` recording & reorg truncation, parallel `verify_script_batch`, typed `ChainEvent`s | Done |
| `veins/` | P2P v1 framing, Linux `epoll` multi-peer IBD with out-of-order disk staging (`ibd_stage` / direct Core archive), local disk reindex feed (`BLOODMONEY_REINDEX_FROM` + auto-replay), IPv4 DNS seed discovery, `$datadir/peers.txt` good-peer caching, 3s head-of-line hedging, 16-block parallel decode/precheck, cross-block script verification pipeline, dynamic Linux `MemAvailable` pressure throttling, live tip-following + BIP152 compact blocks + tx relay + built-in Electrum 1.4 JSON-RPC TCP server + Esplora/`mempool.space` HTTP/1.1 & WebSocket backend | Done |
| `newblood/` | Cluster Mempool (`MAX_CLUSTER_SIZE = 64`, singleton O(log N) fast path, greedy ancestor linearization + convex-hull chunking, O(K) chunk streaming, feerate-diagram RBF, opportunistic 1p1c packages, O(log N) bounded-RAM eviction, atomic `mempool.dat` persistence, confirmed-block fee estimator + `mempool.get_fee_histogram`) | Done |
| `stone/` | Block template builder (O(K) cluster-chunk packing, deferred exact-weight `DeferredTemplate.seal`, BIP34, BIP113, BIP141 witness commitment) + native Stratum Local (`bip-stratum-local`, Cap'n Proto + High-Bit `PrefixSlicer`) server over TCP (`stratum-local://`) and Unix IPC (`stratum-local+unix://`) | Done |
| `node/` | CLI entry point (`btc.node.main`) with `BLOODMONEY_MODE`, unified `BLOODMONEY_MEM_MB` budget, auto worker-thread capping (`cores` <=4, `cores-1` 5-7, `cores-2` 8+), graceful `SIGINT`/`SIGTERM` flush, automatic tip compaction, auto-migration `shindex/ -> index/`, auto local `blocks/` replay, `BLOODMONEY_REINDEX_FROM`, AssumeUTXO `utxo.dat` import/export, and offline `BLOODMONEY_COMPACT=1` | Done |

## Build and test

Requires Blood `0.0.30` (pinned in `workspace.blood`), Clang 18+, and `libsecp256k1.a` (e.g. from a local Bitcoin Core build).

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
| `BLOODMONEY_MAX_PEERS` | auto (`8 -> 48` IBD, `8` live) | Target concurrent peers (unset auto-scales up to 48 during IBD with out-of-order disk staging, then re-tunes to 8 at tip) |
| `BLOODMONEY_MEM_MB` | auto (33% `MemAvailable`, 128-32768 MiB) | Unified RAM budget (80% `utxo.hot` / 20% `raw_reorder`, or 60%/20%/20% with Electrum `shindex.hot`) |
| `BLOODMONEY_MEMPOOL_MB` | `min(300, BLOODMONEY_MEM_MB)` | Max RAM budget (MiB) for the in-RAM mempool in live follow mode |
| `BLOODMONEY_MIN_RELAY_FEERATE` | `100` (`0.1 sat/vB`) | Minimum mempool/relay fee rate in `sat/kvB` (matches Bitcoin Core v30 default) |
| `BLOODMONEY_THREADS` | auto (`cores` <=4, `cores-1` 5-7, `cores-2` 8+) | Worker thread cap (also respects `BLOOD_THREADS`) |
| `BLOODMONEY_DATADIR` | `bloodmoney_data` | Data directory (`headers.bin`, `peers.txt`, `utxo/`, optional `blocks/`, `index/`, and `stats/`; legacy `shindex/` auto-migrates to `index/`) |
| `BLOODMONEY_MODE` | auto (`pruned`) | Node storage/index role: `pruned`, `wallet`, `indexed`, `archival`, or `explorer` (when unset, inferred from `BLOODMONEY_ARCHIVE`, Electrum/HTTP listeners, and `BLOODMONEY_LOAD_UTXO`) |
| `BLOODMONEY_REINDEX_FROM` | unset | Feed blocks directly from a local `bloodmoney` (`BMB1`/`Core`) or Bitcoin Core (`blkNNNNN.dat`) blocks directory through the 16-block parallel validator and exit (on normal startup, an existing `$datadir/blocks` ahead of `utxo/` is also auto-replayed before P2P sync) |
| `BLOODMONEY_ARCHIVE` | `0` | Legacy shorthand for `BLOODMONEY_MODE=archival` (or `explorer` when Electrum/HTTP is enabled); ignored if `BLOODMONEY_MODE` is set |
| `BLOODMONEY_ARCHIVE_FORMAT` | `compact` (when archive enabled) | `compact` (`BMB1` selective witness compression, ~23% smaller) or `core` (raw uncompressed Bitcoin Core `blkNNNNN.dat`); both coexist transparently |
| `BLOODMONEY_FOLLOW` | `0` | Set `1` to stay connected after IBD, following live tip blocks and handling automatic reorgs |
| `BLOODMONEY_COMPACT` | `0` | Set `1` to run offline full compaction into a single `WSEG0005` base segment and exit |
| `BLOODMONEY_DUMP_UTXO` | unset | Export live UTXO set to a Bitcoin Core-compatible `dumptxoutset` v2 (`utxo.dat`) file (printing `hash_serialized_3` and `MuHash3072`) and exit |
| `BLOODMONEY_LOAD_UTXO` | unset | Stream-import a Bitcoin Core `dumptxoutset` v2 (`utxo.dat`) file, `-` (stdin pipe), or `unix:///path/to/utxo.sock` (raw stream or `curl --unix-socket ... -T`) directly into `WSEG0005`, verify `hash_serialized_3`, and sync delta blocks to tip (embeds `SHX` automatically in `wallet`/`indexed`/`explorer` modes) |
| `BLOODMONEY_LOAD_UTXO_UNSAFE` | `0` | Set `1` to allow `BLOODMONEY_LOAD_UTXO` with custom or regtest snapshots not in hardcoded AssumeUTXO params (still verifies header-chain membership) |
| `BLOODMONEY_STRATUM_TCP` | unset | Bind Stratum Local Direct Framed TCP listener (e.g. `127.0.0.1:3332`) in follow mode |
| `BLOODMONEY_STRATUM_UNIX` | unset | Bind Stratum Local Unix domain socket IPC path (e.g. `/tmp/bloodmoney-stratum.sock`) in follow mode |
| `BLOODMONEY_STRATUM_PAYOUT` | unset | Hex-encoded coinbase payout `scriptPubKey` for Stratum Local templates |
| `BLOODMONEY_STRATUM_GRAFFITI` | unset | Optional ASCII coinbase graffiti string embedded in Stratum Local templates |
| `BLOODMONEY_STRATUM_GRAFFITI_BUDGET` | `0` | Optional max bytes reserved in coinbase scriptSig for Stratum Local miner graffiti (`0..255`) |
| `BLOODMONEY_ELECTRUM_TCP` | unset | Bind built-in Electrum 1.4 JSON-RPC TCP server (e.g. `0.0.0.0:50001`) in follow mode |
| `BLOODMONEY_HTTP_TCP` | unset | Bind built-in Esplora + `mempool.space` HTTP/1.1 + WebSocket (`/api/v1/ws` and `/`) backend (e.g. `0.0.0.0:8999`) in follow mode |
| `BLOODMONEY_ELECTRUM_DECOYS` | `2` (pruned) / `0` (archival) | Neutrino-style era-matched decoy block fetches per on-demand P2P historical block lookup in pruned + indexed Electrum mode |
| `BLOODMONEY_ELECTRUM_LOOKUP_LIMIT` | `5000` | Max confirmed txs per scripthash query (`0` = unlimited), protecting disk reads and live latency on high-reuse addresses |
| `BLOODMONEY_ASSUMEVALID` | mainnet block `982,634` | Default mainnet hash `000000000000000000007ad0130c16ef4a99593e3a89fbc1b90c106c4a40454a`; set `0` for full script verification from genesis, `64-char hash` or `height` for custom cutoff, or `1` to skip IBD scripts (live tip blocks always verify) |
| `BLOODMONEY_HEADERS_ONLY` | `0` | Set `1` to sync headers only |
| `BLOODMONEY_PROGRESS_EVERY` | `1000` | Progress log interval in blocks |
| `BLOODMONEY_HOT_LIMIT` | unset | Optional entry-count override for `utxo.hot` (disables byte-budget mode) |
| `BLOODMONEY_BATCH_WINDOW` | `0` (auto) | Optional fixed per-peer in-flight block window override (auto = up to 64 with disk staging) |
| `BLOODMONEY_STAGE_MB` | auto (`0` <8 GiB, `512` 8-24 GiB, `2048` 24+ GiB) | Max rolling disk staging budget (MiB) in `$datadir/ibd_stage` for out-of-order IBD in pruned and `compact` modes (`0` disables rolling disk staging to protect page cache on 8 GiB hosts and SD cards; `core` archival stages directly into `blocks/blkNNNNN.dat`) |

## License

Licensed under the [MIT License](LICENSE).
