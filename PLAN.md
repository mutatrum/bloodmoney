# bloodmoney Architecture and Plan

## Goal

Build an MVP Bitcoin full node in Blood capable of Initial Block Download (IBD) to tip across Bitcoin networks (`Mainnet`, `Testnet3`, `Testnet4`, `Testnet5`, `Signet`, `Regtest`), while keeping clean boundaries for future extensions (such as a Stratum local IPC / SV2 template provider, mempool, or optional archival indexers).

## Core Architectural Invariants

1. **Pure consensus core (`wire`, `bloodline`, `bloodtest`).**
   - Consensus logic declares no I/O services (`std.sys.Fs`, `std.sys.Net`, `std.sys.Clock`, `std.sys.Random`).
   - External dependencies enter strictly through Blood services (`Coins`, `Sigs`), resolved statically at compile time via `provide`.
2. **Swappable services at every boundary.**
   - `btc.bloodline.Coins`: backed by `Coins.Mem` (tests/vectors), `Coins.Kv` (early bring-up), or `bloodbank` (target generational UTXO store).
   - `btc.bloodtest.Sigs`: backed by `Sigs.Secp` (FFI to `libsecp256k1` with ECDSA + lax DER + Schnorr), wrapped by `Sigs.AssumeValid` for ancestor-gated IBD skip, or `Sigs.Fake` in unit tests.
   - `std.sys.Net` / `std.sys.Fs` / `std.sys.Clock`: swapped for `SimNet` / `MemFs` / `SimClock` in deterministic end-to-end tests.
3. **Single owner per mutable state, connected by channels.**
   - One owner each for `HeaderChain`, the block download scheduler, and the sequential block-connect / UTXO stage.
   - Blocks move between stages by ownership (`move`), avoiding shared locks.
   - Data parallelism (`par_map`, `par_for_chunks`) is used only for pure context-free block checks and per-block script verification over borrowed read-only `[Coin]` views.
4. **Target storage: pruned two-tier generational UTXO store (`bloodbank`).**
   - Hot tier: bounded RAM `std.SecureMap<OutPoint, Coin>` + small flush WAL absorbing short-lived UTXO churn.
   - Cold tier: 1 to 3 immutable, tightly packed segments mapped read-only via `std.sys.Fs.mmap_ro_fd`, paired with a compact in-RAM spent bitset (~21 MB for ~170M UTXOs) and a rolling ~288-block undo log (`pulse`) for reorgs.
   - Periodic streaming merge of cold segments when spent density crosses threshold; atomic manifest swap on commit.
5. **Extension hooks from day one.**
   - Block connection emits typed chain events (`BlockConnected`, `BlockDisconnected`, `TipChanged`) so future consumers (Stratum local IPC, mempool `newblood`, or optional `txindex`/scripthash/block-archive indexers) subscribe without changing consensus or UTXO storage.

## Vertical Slices

### Slice 1: `wire` (Done)
- `CompactSize` (canonical, minimal-encoding enforced), LE readers/writers, `sha256d`, display hex.
- `Header`, `OutPoint`, `TxIn`, `TxOut`, `Tx` (legacy + BIP141 SegWit, strict empty-witness rejection, `txid`, `wtxid`, `weight`, `vsize`), `Block`.
- `compute_merkle_root` with CVE-2012-2459 duplicate-pair mutation detection.
- **Gate:** Real mainnet genesis block round-trip, SegWit tests, CVE-2012-2459 test, `std.Tape` property/fuzz tests. (Passing)

### Slice 2: `bloodline` + `veins` headers-only sync (Done)
- `ChainParams` for all 6 networks (`Mainnet`, `Testnet3`, `Testnet4` / BIP94, `Testnet5` / BIP95, `Signet`, `Regtest`).
- `pkg/uint` `U256`/`U512` PoW (`SetCompact`/`GetCompact`, `GetBlockProof`, 2016-block retarget with 4x clamp, Testnet3/4 20-min min-difficulty fallback, BIP94 retarget base).
- `HeaderChain` tree, MTP over last 11 headers, best-chainwork selection, exponential block locator, atomic file persistence.
- P2P v1 framing (`version`, `verack`, `ping`/`pong`, `getheaders`, `headers`) and `sync_headers_on_fd`.
- **Gate:** Deterministic end-to-end header sync over `SimNet.pair()` + `MemFs` passing. (Passing)

### Slice 3: Crypto bring-up (`bloodtest`) (Done)
- Pure-Blood RIPEMD-160, `hash160`, and BIP340/341 `tagged_hash`.
- Narrow `libsecp256k1` FFI bindings (`SecpContext`, ECDSA strict + pure-Blood pre-BIP66 `parse_der_lax_to_compact`, high-S normalization, BIP340 Schnorr, BIP341 Taproot tweak check) behind `btc.bloodtest.Sigs` (`Sigs.Secp` / `Sigs.Fake`).
- **Gate:** RIPEMD-160, ECDSA (strict + lax DER + high-S), BIP340, and BIP341 vectors pass. (Passing)

### Slice 4: Block contextual rules + Script interpreter (`bloodtest`) (Done)
- Context-free and contextual block/tx validation: coinbase rules, BIP34, BIP141 witness commitment, weight limit, subsidy + fee checks, coinbase maturity, finality.
- Sighash engine: legacy (`OP_CODESEPARATOR`, `FindAndDelete`, `SIGHASH_SINGLE` bug), BIP143 SegWit v0, BIP341/342 Taproot.
- Script VM: Legacy, P2SH, native and P2SH-wrapped SegWit v0 (`P2WPKH`/`P2WSH`), Taproot v1 (key-path + script-path, `OP_CHECKSIGADD`, `OP_SUCCESSx`), BIP65 CLTV, BIP112 CSV, BIP66 `DERSIG`.
- **Gate:** Vendored suites in `testdata/` all passing (`core/sighash.json` 500/500, `core/bip341_wallet_vectors.json`, `core/tx_valid.json`, `core/tx_invalid.json`, `core/script_tests.json`, and `rbitcoin/script_tests.json`). (Passing)

### Slice 5: UTXO storage + reorgs (`bloodbank`, `pulse`) (Done)
- Implemented `GenUtxoStore` in `bloodbank`: hot RAM `Map<OutPointKey, HotDelta>` + immutable sorted `std.ReadMap` (`mmap_ro_fd`) cold segments + in-RAM spent bitsets + automatic streaming merge compaction (> 3 segments or >= 40% spent) + atomic `MANIFEST` commit.
- Implemented `ChainState` in `pulse`: `connect_block`, `disconnect_tip` with rolling `BlockUndo` log, and typed `ChainEvent`s (`BlockConnected`, `BlockDisconnected`, `TipChanged`).
- **Gate:** Deterministic crash-recovery, multi-generation compaction, coinbase maturity, fee award, and cross-flush reorg tests passing under `MemFs`. (Passing)

### Slice 6: End-to-end IBD (`veins`, `node`) (MVP Done; hardening next)
- Added `GetData` (`MSG_WITNESS_BLOCK`) and `Block` P2P v1 codecs in `veins/p2p.blood`.
- Implemented `ibd_sync_on_fd` / `ibd_sync_from_addr` in `veins/ibd.blood`: handshake, headers-first sync, height-window `getdata`, out-of-order `Map` reorder buffer, sequential `ChainState.connect_block`, and UTXO flush.
- Wired full IBD CLI in `node/main.blood` (`BLOODMONEY_CHAIN`, `BLOODMONEY_PEER`, `BLOODMONEY_DATADIR`, `BLOODMONEY_ASSUMEVALID`) with `Sigs.Secp(ctx)`.
- **Gate:** Deterministic end-to-end IBD test over `SimNet.pair()` + `MemFs` with out-of-order block delivery, interleaved `ping`/`pong`, UTXO persistence, and reload passing (`32/32` workspace tests passing). (Passing)
- **Completed hardening (live-tested past 877k mainnet blocks, 186.5M+ live UTXOs):**
  - Multi-level size-tiered linear streaming compaction (`MAX_COLD_SEGMENTS = 8`), obsolete segment unlinking, `WSEG0004` per-txid grouped O(1) partitioned open-addressed hash index (`base_slot: u32` + Bitcoin Core `CompressAmount` + compressed scripts + exact `written_txs` hash-table sizing + in-RAM non-base Bloom filters + `std.ReadMap.advise` hints, seamless read-v3/write-v4 upgrade, <= 64 MiB peak compaction RAM), `compact_all` (automatic on reaching tip and via offline `BLOODMONEY_COMPACT=1`), O(1) `spend_known` + O(1) cold-segment spent-bit flush, 8-core `std.tasks.par_map` parallel cold-segment UTXO lookups (`get_cold_batch_loc`), inline `<=34B` `ScriptBuf`, background compaction with spent-delta replay (`flush_defer_compact` / `run_compaction_job_bg` / `apply_compaction`), and byte-tracked `hot_bytes_limit` with dynamic `/proc/meminfo` `MemAvailable` pressure throttling in `bloodbank/store.blood` and `veins/multi_ibd.blood`.
  - 8-core `std.tasks.par_map` parallel script verification (`shareable service Sigs`), single-pass parallel `TxPrecheck` (`txid`/`wtxid`/weight/legacy-sigops), lazy per-tx BIP143/BIP341 sighash cache (`PrecomputedTxData`), BIP342 Tapscript validation weight budget, and `OP_SUCCESSx` early-return parity (all 126 `#CONTROLBLOCK#`/`#TAPROOTOUTPUT#` Core Tapscript vectors enabled and passing).
  - Full block-level consensus checks wired in `ChainState.connect_block`: BIP34, BIP30, `IsFinalTx` (with BIP113 MTP cutoff), BIP68 relative locktimes, 80,000 weighted sigop cost limit, transactional UTXO rollback on mid-block failure, `reorg_to_branch` fork-choice reorgs, BIP325 Signet block signature verification (tested on real Signet blocks #1 and #100,003 with `libsecp256k1`), and 64-byte tx malleability detection.
  - Resumable IBD from `MANIFEST` + `block_times` seeding, graceful `SIGINT`/`SIGTERM` flush via `std.sys.Signals.Live`, incremental `headers.bin` checkpointing, `$datadir/peers.txt` good-peer caching, `HeaderChain.trim_index()` (~250 MiB RAM saved during block IBD), unified `BLOODMONEY_MEM_MB` memory budget (auto = 25% `MemAvailable`, 128-32768 MiB), multi-peer `std.sys.Poll` (`epoll`) + `std.sys.Dns` seed discovery, 5s handshake / 10s header timeouts, zero-copy `PeerBuf.off` cursor, 3s head-of-line hedging, `notfound` immediate requeue, 8-core parallel P2P checksum + `Block.decode_exact` batching, and cross-block script verification pipelining (`std.sync.Channel` + `fork` overlapping Batch N-1 script verification with Batch N decode/UTXO/socket reads, joining before every `MANIFEST` flush).

## Post-MVP Roadmap (Archival + Mining)

### Phase 1: Always-On Archival Node (`bloodbank`, `veins`, `node`) (Done)
- **Live tip-following (`veins/live.blood`):** `follow_tip_on_fds` / `follow_tip_multi_addrs` stays connected after IBD reaches tip (`BLOODMONEY_FOLLOW=1`), handles `sendheaders` / `headers` / `inv(MSG_BLOCK)`, fetches new tip blocks immediately, persists `MANIFEST` + `headers.bin`, and triggers `ChainState.reorg_to_branch` automatically on live forks.
- **Core-compatible archival block store (`bloodbank/archive.blood`, `BLOODMONEY_ARCHIVE=1`):** writes Core-format 128 MiB `blocks/blkNNNNN.dat` (`[magic][len][raw_block]`) + 48-byte append-only `block_index.bin` with O(1) `pread` lookups, offline `reindex_from_blk_files` from an existing Core `blocks/` directory, and serves `getdata(MSG_BLOCK / MSG_WITNESS_BLOCK)` + `getheaders` to peers.
- **Gate:** Deterministic `BlockArchive` rollover/reindex test and `SimNet` live tip-following + automatic fork reorg + archival `getdata` serving test passing (`50/50` workspace tests). (Passing)

### Phase 2: Mempool & Tx Relay (`newblood`, `veins`, `node`) (Done)
- **In-RAM mempool (`newblood/mempool.blood`):** validates unconfirmed transactions against `ChainState.utxo` + in-mempool parents, tracks CPFP ancestor/descendant package fee-rates, enforces BIP125 RBF, evicts lowest descendant fee-rate packages at RAM cap (raising `mempool_min_feerate`), handles `on_block_connected` / `on_block_disconnected`, provides `top_by_ancestor_feerate` for template assembly, and atomically persists/reloads `mempool.dat` in parent-before-child topological order.
- **P2P tx relay (`veins/p2p.blood`, `veins/live.blood`, `node/main.blood`):** handles `MSG_TX` / `MSG_WITNESS_TX`, `P2pMessage.Tx`, `inv`/`getdata` relay, confirmation eviction, and `$datadir/mempool.dat` load/save across restarts.
- **Gate:** Deterministic `newblood` CPFP/RBF/eviction/`mempool.dat` test and `SimNet` live P2P tx admission + `getdata` serving test passing (`51/51` workspace tests). (Passing)

### Phase 3: Mining Backend (`stone`) (Done)
- **Block template builder (`stone/template.blood`):** packs highest CPFP ancestor-feerate packages within the 4M weight and 80k sigops limits (BIP34 height, BIP113 MTP locktime finality, BIP141 `default_witness_commitment`, 1-based `depends`, `build_coinbase`, `assemble_block`).
- **Native Stratum Local server (`stone/stratum_wire.blood`, `stone/stratum_server.blood`):** full `bip-stratum-local` (`@0xbf812c39e2a4a701`) single-segment unpacked Cap'n Proto codec + High-Bit `PrefixSlicer` + coinbase/Merkle/header derivation, multi-client Direct Framed TCP (`BLOODMONEY_STRATUM_TCP`, port `3332`) and Unix Domain Socket IPC (`BLOODMONEY_STRATUM_UNIX` via `std.sys.Unix.Live`), wired into `veins/live.blood` and `node/main.blood` with automatic template push on `TipChanged` and `SubmitSolution` block broadcast.
- **Gate:** Verified byte-for-byte against all 9 official `bip-stratum-local` test vectors plus deterministic `SimNet` end-to-end Stratum Local handshake/template/submit tests (`59/59` workspace tests passing). (Passing)

### Phase 4: Optional Extras
- **Electrum 1.4 JSON-RPC server + `SHSEG003` `ShIndex` + Zstd `BlockArchive` (`bloodbank/archive.blood`, `bloodbank/shindex.blood`, `veins/electrum.blood`) (Done):** built-in non-blocking newline-delimited JSON-RPC TCP server (`BLOODMONEY_ELECTRUM_TCP`), disk-backed `SHSEG003` (`block_spans.bin` binary search with zero `tx_locs.bin`, 12B `tx_by_id` with full 32B `txid` verification, 24B 96-bit `sh_to_txs` + delta-varint postings, O(reorg-tail) `orphaned_ranges`, 64-partition background streaming compaction), inline IBD indexing, off-thread disk query worker, `BLOODMONEY_ELECTRUM_LOOKUP_LIMIT` (default `5000`), live `headers`/`scripthash` push notifications, and P2P `Inv(MSG_WITNESS_TX)` relay on broadcast (verified live with Sparrow Wallet on `testnet5`).
- **Pruned + indexed Electrum mode (`veins/electrum.blood`, `veins/live.blood`, `node/main.blood`) (Done):** decouples `BLOODMONEY_ARCHIVE` from `BLOODMONEY_ELECTRUM_TCP` (~65 GB total mainnet SSD); defers Electrum queries missing local blocks, fetches them on-demand over P2P from `NODE_NETWORK` peers with Neutrino-style era-matched decoy blocks (`BLOODMONEY_ELECTRUM_DECOYS`), shuffled request order, timeout/`notfound` peer failover, header-hash + Merkle-root verification, 64-block in-RAM LRU + sparse Zstd `BlockArchive` disk cache (decoys discarded without caching), and broadcast peer isolation (`63/63` workspace tests passing).
- Inbound P2P listener (`BLOODMONEY_LISTEN`) + `addr`/`addrv2` peer gossip.
- **Fee estimator + `mempool.get_fee_histogram` (`newblood/fees.blood`, `newblood/mempool.blood`, `veins/electrum.blood`, `veins/live.blood`) (Done):** exponentially decayed 24-bucket (`1..10,000 sat/vB`) confirmed-block fee-rate estimator across 6 confirmation horizons (`1, 2, 4, 6, 12, 24` blocks, 85% success threshold), combined with live mempool backlog depth (`target_blocks * 1 vMB`) and active mempool/relay floor; wired into Electrum 1.4 `blockchain.estimatefee`, `blockchain.relayfee`, and `mempool.get_fee_histogram` (`66/66` workspace tests passing).
- BIP324 v2 encrypted transport (opportunistic wire privacy).
- **BIP152 Compact Blocks (`veins/compact.blood`, `veins/p2p.blood`, `veins/live.blood`) (Done):** pure-Blood SipHash-2-4 (verified against official RFC vector), BIP152 v2 (`wtxid`) 6-byte short txids, differential index codecs, `sendcmpct` (high-bandwidth for first 3 peers, low-bandwidth for the rest), zero-round-trip `cmpctblock` reconstruction directly from `newblood` mempool (zero extra disk/RAM index), `getblocktxn`/`blocktxn` missing-tx recovery with Merkle-root check + full-block fallback, and `getdata(MSG_CMPCT_BLOCK)`/`getblocktxn` serving (`65/65` workspace tests passing).
- **Cluster mempool in `newblood` + deferred exact-weight template sealing in `stone` + sub-second WS streaming in `veins/esplora.blood` (Done):** replaced ancestor/descendant feerate ranking with a single maintained sorted chunk-feerate index (`newblood/cluster.blood`, `MAX_CLUSTER_SIZE = 64`, singleton O(log N) fast path, greedy ancestor linearization + monotone convex-hull chunking, `BTreeMap<ChunkOrderKey, u64>`), unlocking all five in one shot: (1) straight O(K) chunk-aggregated streaming for `esplora_mempool_blocks_json` with zero full-mempool sort, (2) real-time Mempool Goggles incremental `{added, removed, changed}` deltas (`esplora_projected_block_txs_delta_json`), (3) sub-second (~500ms) WS fast ticks for `transactions`, `rbfLatestSummary`, and Goggles deltas while keeping heavy aggregate snapshots throttled at ~3s (and skipping cache rebuilds when 0 WS clients are connected), (4) O(K) `build_deferred_template` (>4M WU snapshot) + `DeferredTemplate.seal(exact_coinbase_weight, exact_coinbase_sigops)` (`stone/template.blood`, cf. `bitcoin/bitcoin#35596` / `#36834`), and (5) O(log N) lowest-chunk RAM-cap eviction + `feerate_diagram_better` RBF evaluation.
- Native Electrum TLS (`50002`, via `pkg/tls`).
- SOCKS5 / Tor proxy support (`BLOODMONEY_PROXY`) + `.onion` v3 and I2P (SAM v3.1 via `127.0.0.1:7656`) peer dialing via `addrv2` (BIP155).
- Blood-native node control (`$datadir/control.sock` + `bloodmoney ctl` sharing typed `@derive(ToJson, FromJson)` `NodeRequest`/`NodeResponse`), plus optional `BLOODMONEY_HTTP_TCP` serving `/metrics` (Prometheus), `/status` (JSON), an embedded single-page live status dashboard at `GET /`, and an optional minimal `bitcoin-cli` JSON-RPC adapter.
- **Modern P2P tx-relay polish (`veins/p2p.blood`, `veins/sync.blood`, `veins/live.blood`, `newblood/mempool.blood`) (Done):** BIP133 `feefilter` (advertises our mempool/relay floor on connect + periodic 60s updates on floor change, and honors each peer's `feefilter` before relaying `inv`) + BIP339 `wtxidrelay` (negotiated pre-`verack`, O(1) `wtxid_index` in `Mempool`, `MSG_WTX` `inv`/`getdata` relay and serving), full-RBF by default, 128-tx orphan buffer, 1,024-tx BIP152 `extra_txs` ring buffer, and opportunistic 1p1c package acceptance.
- **Esplora + `mempool.space` HTTP/1.1 + WebSocket backend (`veins/esplora*.blood`) (Done):** built-in non-blocking `BLOODMONEY_HTTP_TCP` server supporting `/api/...`, `/api/v1/...`, and RFC 6455 WebSocket (`/api/v1/ws` and `/`) with `mempool-frontend` drop-in support (live blocks, projected mempool blocks, Mempool Goggles `track-mempool-block`, recommended fees, difficulty adjustment, mining pool attribution, and zero-index REST endpoints).
- **AssumeUTXO + 5-minute cold-start Electrum/Esplora (`bloodbank`, `bloodline`, `veins`, `node`):**
  - Core `dumptxoutset` v2 (`utxo.dat`) exporter + streaming importer (`BLOODMONEY_DUMP_UTXO`, `BLOODMONEY_LOAD_UTXO`, stdin `-`, and `unix://` socket supporting raw streams or `curl --unix-socket ... -T`), verified against Core's official `hash_serialized_3` anchors in `bloodline/assumeutxo.blood` (Done; live-verified on mainnet `965,000` in 1m 51s).
  - **Live-UTXO `WSEG0005` `SHX` index (`bloodbank/utxo_shx.blood`, `bloodbank/store.blood`, `bloodbank/snapshot.blood`) (Done):** optional trailing 64-partition `sh12 -> [u40_group_off]` index embedded inside `WSEG0005` (~1.75 GiB for 165.7M live UTXOs, zero IBD overhead when `shx_offset = 0`), wired into Electrum (`get_balance`, `listunspent`) and Esplora (`/address/:addr/utxo`, `/scripthash/:sh/utxo`) for O(1) `< 1 ms` live UTXO queries in pruned/AssumeUTXO nodes and mega-addresses on archival nodes.
- **Node Modes & Switches (`BLOODMONEY_MODE=pruned|wallet|indexed|archival|explorer`) (Done):** replaced `BLOODMONEY_UTXO_SHX` + implicit `shindex/` coupling with a single `BLOODMONEY_MODE` selector (with automatic backwards-compatible inference from `BLOODMONEY_ARCHIVE`, Electrum/HTTP listeners, and `BLOODMONEY_LOAD_UTXO` when unset):

  | Mode (`BLOODMONEY_MODE`) | Mainnet Disk | On Disk | `utxo.dat` Fast-Start |
  |---|---|---|---|
  | **`pruned`** *(default)* | ~12 GiB | `headers.bin`, `utxo/` (`WSEG0005`) | Native (~2 min) |
  | **`wallet`** | ~14 GiB | `pruned` + `WSEG0005` `SHX` (live UTXOs/balances, no spent pre-history) | Native (~2 min) |
  | **`indexed`** | ~85 GiB | `wallet` + `index/` (`SHSEG004`: `tx_by_id` + `sh_to_txs`) + P2P decoys | Genesis IBD (or via #3 Phase 2) |
  | **`archival`** | ~515 / 720 GiB | `pruned` + `blocks/` (`compact` `BMB1` or `core`) | Genesis IBD (or via #3 Phase 2) |
  | **`explorer`** | ~595 / 800 GiB | `archival` + `WSEG0005` `SHX` + `index/` (`SHSEG004`) + `stats/` (`block_stats.bin` + `tx_fees.bin`) | Genesis IBD (or via #3 Phase 2) |

- **Out-of-Order Disk-Staged IBD Downloader + Larger Validation Batches + 2-Pass `madvise(MADV_WILLNEED)` + `MADV_PAGEOUT` + Height-Ordered `WSEG0005` (`veins/multi_ibd.blood`, `bloodbank/store.blood`, `bloodbank/archive.blood`, `bloodbank/shindex.blood`, `pulse/chainstate.blood`, `node/main.blood`) (Done):** dedicated P2P downloader scales up to 48 peers (128 DNS seed candidates, +4 peers every 15s, up to 64 blocks in flight per peer), writing out-of-order blocks straight into unordered `blocks/blkNNNNN.dat` + `block_index.bin` (direct `Core` archival, bounded by `stage_budget_bytes` / 2,048 blocks to stay hot in RAM page cache with zero HDD read seeks) or a RAM-aware `RollingBlockStage` (`$datadir/ibd_stage`, 64 MiB files unlinked immediately on consumption, auto-sized `0` <8 GiB / `512 MiB` 8-24 GiB / `2048 MiB` 24+ GiB), eliminating redundant full-block P2P re-checksums, parallelizing `ShIndex` scripthash pre-hashing across worker cores (`prehash_block_for_shindex`), feeding 16-block parallel validation batches, issuing Pass-1 `madvise(MADV_WILLNEED)` readahead (`getpagesize()`-aligned for 4 KiB x86_64 and 16 KiB Pi 5 ARM64 pages), evicting completed IBD `blocks/` and `index/` files from page cache via `madvise(MADV_PAGEOUT)`, and ordering `WSEG0005` data records descending by creation height (O(N) counting sort + hot-head priming, cutting Pi 5 NVMe major page faults in half).
- **Planned Next Building Blocks (in execution order):**
  1. **Explorer `stats/` Subsystem (`stats/block_stats.bin` + `stats/tx_fees.bin`) + Recent-Block `undo_log` Treemap + Local Disk Reindex (`BLOODMONEY_REINDEX_FROM`):**
     - *Recent blocks (0 disk):* wire `ChainState.undo_log` into `/api/v1/block/:hash/summary` (and recent block `medianFee`/`feeRange`) for instant live-timeline treemaps.
     - *`stats/block_stats.bin` (~60 MiB, fixed 64B/block, explorer mode):* stores `total_fees`, `tx_count`, `weight`, `size`, `median_fee`, `fee_range[7]`, `pool_id`, `flags`, `fees_offset`, `fees_len`, enabling `< 0.1 ms` `/api/v1/blocks`, `/api/v1/mining/reward-stats/:N`, and `/api/v1/mining/pools/:period` with zero block decompression.
     - *`stats/tx_fees.bin` (~2.9 GiB, append-only varint fee per non-coinbase tx, explorer mode):* indexed by `(fees_offset, fees_len)` in `block_stats.bin` for `< 5 ms` `/api/v1/block/:hash/summary` treemaps across the entire chain back to genesis. Both files use `utxo/MANIFEST` `tip_height` as the single source of truth (truncate on `open()` / `disconnect_tip`, zero extra `META` or WAL).
     - *`BLOODMONEY_REINDEX_FROM`:* feed blocks directly from an existing local `bloodmoney` (`BMB1`/`Core`) or Bitcoin Core (`blkNNNNN.dat`) directory into the parallel batch validator for offline reindex and network-free CPU/NVMe benchmarking.
  2. **Background `0 -> snapshot` AssumeUTXO Validation (2 Phases):**
     - *Phase 1 (`pruned` & `wallet`):* run a throttled, isolated background IBD into `utxo_bg/` (with `SNAPSHOT_PENDING` marker + `stop_flag` pause/resume across restarts), verify `hash_serialized_3` at `snapshot_height`, then delete `utxo_bg/`.
     - *Phase 2 (`indexed`, `archival` & `explorer`):* backfill `blocks_bg/`, `index_bg/`, and `stats_bg/` during the same pass and adopt them into live storage on completion, unlocking ~2-minute `utxo.dat` boot for all 5 modes.
  3. **Optional `txindex_only` toggle on `index/` (`SHSEG004`):** `SHSEG004` already provides full `tx_by_id` (`12 bytes/tx`, ~14 GiB) in `indexed` and `explorer` modes; adding a `txindex_only` flag that skips `sh_to_txs` gives `archival` mode a Core `-txindex=1` equivalent with zero new file format. (Optional pointer-only `rev_ptr` ~15 GiB undo archive remains deferred for arbitrary-height `utxo.dat` rewind.)
  4. **Networking & Operations:** `$datadir/control.sock` + `bloodmoney ctl`, inbound P2P listener (`BLOODMONEY_LISTEN`) + `addr`/`addrv2`, SOCKS5/Tor/I2P, native Electrum TLS (`50002`), and BIP324 v2 transport.
  5. **8-way AVX2 multi-buffer SHA-256 (optional polish / upstream Blood):** batch short 32-to-64-byte hashes (Merkle pairs, `scriptPubKey -> scripthash`, `sha256d` second round) via `std.crypto.sha256_batch` (upstream) or a small AVX2 C helper to eliminate the ~16% `__blood_sha256_scalar` CPU slice on non-`sha_ni` x86_64 CPUs.
- **Adaptive `utxo.hot` memory budget:** scale `hot_bytes_limit` up to ~50% of `MemAvailable` while `WSEG0005` cold segments are small (`< 4 GiB`) to absorb more short-lived UTXOs in RAM, then taper back down as `WSEG0005` grows toward 11 GiB so Linux `mmap` page cache retains maximum RAM.
- **Additional IBD pipeline headroom (profile-guided):** dedicated P2P downloader thread feeding `raw_reorder` via bounded channel (parallel `electrum_scripthash` SHA-256 and 16-block batches already completed above).
- **Per-`txid` grouped in-RAM `utxo.hot` (`bloodbank/store.blood`) (Done):** `ShardedHotMap` now stores `Map<U256, Vec<HotVoutDelta>>` per shard using Blood `0.0.30`'s `Map.ensure` + `with_value_mut` / `Map.modify`, cutting hot-map hash-table entries ~2x, bumping hot-cache UTXO density by ~50% within the same RAM cap, eliminating `tx_to_group` re-grouping on cold flushes, and avoiding `Map.remove_slow` on partial-tx spends. (`ShIndex` and `Mempool` also switched to in-place `Map.push_entry` / `update_or_insert` / `modify` in `f6762df`.)

### Upstream Blood Tracking (`anomalyco/blood`)

Open upstream issues/enhancements to periodically check and adopt once landed:

| Issue | Status | Impact on `bloodmoney` |
|---|---|---|
| [#2670](https://github.com/anomalyco/blood/issues/2670) / [#6255](https://github.com/anomalyco/blood/issues/6255) / [#8255](https://github.com/anomalyco/blood/pull/8255) | Open (still present in `0.0.28`; draft PR `#8255`) | `[runtime]` Cross-thread small-block slab leak (`SLAB_FULL` slabs never reclaimed when freed by another thread; worked around in `dec581d` by keeping `ShIndex` and `ShardedHotMap` map mutations on the main thread; `BLOOD_RT_NOCACHE=1` is an env-var fallback) |
| [#9753](https://github.com/anomalyco/blood/issues/9753) | Open | `[pkg/secp256k1]` BIP340 Schnorr, x-only pubkey/tweak, and shareable read-only `Context` (replaces custom C FFI in `bloodtest/secp.blood`) |
| [#9708](https://github.com/anomalyco/blood/issues/9708) | Open (Part 1 landed in `0.0.30`) | `[std/lang]` Part 1 (`Map.modify`, `update_or_insert`, `push_entry`, `with_value_mut`) already landed in `0.0.30` and adopted in `f6762df`; only Part 2 (`mut` pattern bindings in `is` / `match`) and `BTreeMap` parity remain |
| [#9705](https://github.com/anomalyco/blood/issues/9705) | Open | `[compiler]` Move captures for non-`Copy` and linear values in `fork {}` (eliminates 1-slot `Channel` workarounds in `live.blood` and `multi_ibd.blood`) |
| [#8310](https://github.com/anomalyco/blood/issues/8310) | Closed (auto-triaged; still missing in `0.0.28`) | `[std]` `std.Hash` / `std.SipHash` for `[u8; N]` (removes `uint.U256` wrapper keys in `Map`s across `bloodbank`, `bloodline`, `veins`) |
| [#1579](https://github.com/anomalyco/blood/issues/1579) | Open (P1) | `[compiler]` `@derive(Show)` / `std.Show` for `[u8; N]` and `Option<[u8; N]>` (allows typed `Option<[u8; 32]>` directly in derived config structs like `IbdConfig`) |
| [#8313](https://github.com/anomalyco/blood/issues/8313) | Open | `[compiler]` Typed error re-propagation and whole-error binding in multi-error `catch` (simplifies multi-error handling in `node/main.blood`) |
| [#8314](https://github.com/anomalyco/blood/issues/8314) | Open | `[compiler]` `view_escapes` ergonomics for `Option<linear T>` (replaces `std.mem.replace(mut opt, .None)` ceremony in `live.blood` / `stratum_server.blood`) |
| [#8315](https://github.com/anomalyco/blood/issues/8315) | Open | `[lint]` Idiomatic best-effort cleanup without `silent_try_discard` / `empty_catch_swallow` |
| [#8309](https://github.com/anomalyco/blood/issues/8309) | Open | `[compiler]` `layer` with `let` + `defer` (`layer_step`) |
| [#8311](https://github.com/anomalyco/blood/issues/8311) | Open | `[compiler]` Linear FFI handle destructor diagnostics |
| [#8312](https://github.com/anomalyco/blood/issues/8312) | Open | `[test]` Preserve `assert a == b` operand diffs inside test helpers |
| [#6391](https://github.com/anomalyco/blood/issues/6391) / [#9153](https://github.com/anomalyco/blood/issues/9153) | Open | `[compiler]` `try` expression ergonomics on multi-error calls (e.g. `std.num.parse_u64`) |

*(Previously filed & already landed in `blood 0.0.25`: `#9706` `ReadMap.advise`, `#9707` AVX2/ARMv8 `sha256`, `#9709` `--symbols` on `--opt 3`, `#8316` `layer_service_mismatch` diagnostics.)*
