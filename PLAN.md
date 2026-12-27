# bloodmoney Architecture and Plan

## Goal

Build an MVP Bitcoin full node in Blood capable of Initial Block Download (IBD) to tip across Bitcoin networks (`Mainnet`, `Testnet3`, `Testnet4`, `Testnet5`, `Signet`, `Regtest`), while keeping clean boundaries for future extensions (such as a Stratum local IPC / SV2 template provider, mempool, or optional archival indexers).

## Core Architectural Invariants

1. **Pure consensus core (`wire`, `bloodline`, `bloodtest`).**
   - Consensus logic declares no I/O services (`std.sys.Fs`, `std.sys.Net`, `std.sys.Clock`, `std.sys.Random`).
   - External dependencies enter strictly through Blood services (`Coins`, `Sigs`), resolved statically at compile time via `provide`.
2. **Swappable services at every boundary.**
   - `btc.bloodline.Coins`: backed by `Coins.Mem` (tests/vectors), `Coins.Kv` (early bring-up), or `written` (target generational UTXO store).
   - `btc.bloodtest.Sigs`: backed by `Sigs.Secp` (FFI to `libsecp256k1` with ECDSA + lax DER + Schnorr), wrapped by `Sigs.AssumeValid` for ancestor-gated IBD skip, or `Sigs.Fake` in unit tests.
   - `std.sys.Net` / `std.sys.Fs` / `std.sys.Clock`: swapped for `SimNet` / `MemFs` / `SimClock` in deterministic end-to-end tests.
3. **Single owner per mutable state, connected by channels.**
   - One owner each for `HeaderChain`, the block download scheduler, and the sequential block-connect / UTXO stage.
   - Blocks move between stages by ownership (`move`), avoiding shared locks.
   - Data parallelism (`par_map`, `par_for_chunks`) is used only for pure context-free block checks and per-block script verification over borrowed read-only `[Coin]` views.
4. **Target storage: pruned two-tier generational UTXO store (`written`).**
   - Hot tier: bounded RAM `std.SecureMap<OutPoint, Coin>` + small flush WAL absorbing short-lived UTXO churn.
   - Cold tier: 1 to 3 immutable, tightly packed segments mapped read-only via `std.sys.Fs.mmap_ro_fd`, paired with a compact in-RAM spent bitset (~21 MB for ~170M UTXOs) and a rolling ~288-block undo log (`badblood`) for reorgs.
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

### Slice 5: UTXO storage + reorgs (`written`, `badblood`) (Done)
- Implemented `GenUtxoStore` in `written`: hot RAM `Map<OutPointKey, HotDelta>` + immutable sorted `std.ReadMap` (`mmap_ro_fd`) cold segments + in-RAM spent bitsets + automatic streaming merge compaction (> 3 segments or >= 40% spent) + atomic `MANIFEST` commit.
- Implemented `ChainState` in `badblood`: `connect_block`, `disconnect_tip` with rolling `BlockUndo` log, and typed `ChainEvent`s (`BlockConnected`, `BlockDisconnected`, `TipChanged`).
- **Gate:** Deterministic crash-recovery, multi-generation compaction, coinbase maturity, fee award, and cross-flush reorg tests passing under `MemFs`. (Passing)

### Slice 6: End-to-end IBD (`veins`, `node`) (MVP Done; hardening next)
- Added `GetData` (`MSG_WITNESS_BLOCK`) and `Block` P2P v1 codecs in `veins/p2p.blood`.
- Implemented `ibd_sync_on_fd` / `ibd_sync_from_addr` in `veins/ibd.blood`: handshake, headers-first sync, height-window `getdata`, out-of-order `Map` reorder buffer, sequential `ChainState.connect_block`, and UTXO flush.
- Wired full IBD CLI in `node/main.blood` (`BLOODMONEY_CHAIN`, `BLOODMONEY_PEER`, `BLOODMONEY_DATADIR`, `BLOODMONEY_ASSUMEVALID`) with `Sigs.Secp(ctx)`.
- **Gate:** Deterministic end-to-end IBD test over `SimNet.pair()` + `MemFs` with out-of-order block delivery, interleaved `ping`/`pong`, UTXO persistence, and reload passing (`32/32` workspace tests passing). (Passing)
- **Completed hardening (live-tested past 453k mainnet blocks):**
  - Multi-level size-tiered k-way streaming compaction (`MAX_COLD_SEGMENTS = 8`), obsolete segment unlinking, in-RAM sparse cold-segment page index (`SPARSE_STRIDE = 512`), O(1) `spend_known` (eliminated 3x redundant cold lookups), and 8-core `std.tasks.par_map` parallel cold-segment UTXO lookups (`get_cold_batch`) in `written/store.blood`.
  - 8-core `std.tasks.par_map` parallel script verification (`shareable service Sigs`), single-pass parallel `TxPrecheck` (`txid`/`wtxid`/weight/legacy-sigops), and lazy per-tx BIP143/BIP341 sighash cache (`PrecomputedTxData`).
  - Full block-level consensus checks wired in `ChainState.connect_block`: BIP34, BIP30, `IsFinalTx` (with BIP113 MTP cutoff), BIP68 relative locktimes, and 80,000 weighted sigop cost limit.
  - Resumable IBD from `MANIFEST` + `block_times` seeding, incremental `headers.bin` checkpointing, multi-peer `std.sys.Poll` (`epoll`) + `std.sys.Dns` seed discovery, 5s handshake / 10s header timeouts, zero-copy `PeerBuf.off` cursor, 3s head-of-line hedging, `notfound` immediate requeue, 8-core parallel P2P checksum + `Block.decode_exact` batching, and cross-block script verification pipelining (`std.sync.Channel` + `fork` overlapping Batch N-1 script verification with Batch N decode/UTXO/socket reads, joining before every `MANIFEST` flush).
- **TODO (next IBD & consensus improvements):**
  - **Inline <=34B scripts + background compaction (`written/store.blood`):** store standard <=34-byte scripts inline in `UtxoEntry`/`SpentCoin` (eliminating 99% of per-UTXO heap allocations), and run `merge_cold_segments` on a background task opening its own read-only `ColdSegment`s by ID, then replay newly flipped spent bits and atomically swap `MANIFEST`.
  - **Immutable O(1) hash index per `ColdSegment` (`written/store.blood`):** replace sorted binary search with an immutable open-addressed hash table (64-bit SipHash of `OutPoint` -> record offset) inside each `seg_N.bin`, keeping `linear std.ReadMap` + `write_atomic` 100% pure idiomatic Blood while dropping cold lookups to O(1) single-page probes past 550k+.
  - **Transactional `connect_block` (`badblood/chainstate.blood`):** keep `utxo.hot` unchanged if a block fails script or subsidy verification mid-way, and wire automatic fork-choice reorgs (`disconnect_tip` -> `connect_block`).
  - **Signet (BIP325) & remaining vectors (`bloodtest`):** wire BIP325 Signet block signature verification (`libbitcoin`'s `signet.cpp` vectors) and optional `block_malleable.cpp` 64-byte tx checks.
  - **Unified memory budget (`BLOODMONEY_MEM_MB`) & memory trim (`node`, `veins`, `bloodline`, `written`):** replace separate `HOT_LIMIT` (UTXOs) and `BATCH_WINDOW` (blocks) tuning with a single `BLOODMONEY_MEM_MB` budget (e.g. 80% byte-tracked `utxo.hot`, 20% byte-budgeted `raw_reorder` clamped to 32 to 256 MiB with adaptive per-peer windowing, keeping the individual env vars as optional overrides); drop `HeaderChain.index` during IBD after header sync (~250 MiB saved) and add Core-style script/varint compression to cold segments (~25 to 30% smaller disk & `RssFile`).

## Post-IBD Extensions (Out of Scope for MVP)

- **`newblood`:** Mempool with ancestor/descendant fee-rate tracking and P2P tx relay.
- **`stone`:** Fee estimator and Stratum local Unix-socket IPC / SV2 template provider subscribing to `TipChanged` events.
- **Optional indexers:** Flat block archive, `txindex`, or scripthash index subscribing to `BlockConnected` events without blocking IBD.
- **BIP324 v2 transport:** Drop-in transport layer in `veins`.
