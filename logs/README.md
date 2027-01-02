# bloodmoney Benchmark Log Index

See [../README.md](../README.md#architecture) for the architecture overview. All runs below are on `akhenaten` (Linux x86_64, 8 vCPUs, 15 GiB RAM, Clang 18.1.8, `--opt 3`, mainnet peer `95.168.173.100:8333` + IPv4 DNS seeds, `verify_scripts=true` with `libsecp256k1`). Runs 01-17 used `blood 0.0.23`; Run 18+ uses `blood 0.0.25`.

| Run | Log file | Heights | Txs | Avg blk/s | Avg tx/s | VmRSS / VmHWM | Active UTXO disk | Notes |
|---|---|---|---|---|---|---|---|---|
| 01 | [bench-01-baseline-0-177k.log](bench-01-baseline-0-177k.log) | 500 -> 177,500 | 2,931,443 | 244 | 4,044 | 468 MiB / 723 MiB | ~108 MiB @ 150k | Baseline: stop-and-wait 32-block `getdata`, full-sort compaction, single-threaded scripts. Cleared BIP30 + P2SH (173,805). |
| 02 | [bench-02-sliding-kway.log](bench-02-sliding-kway.log) | 1 -> 146,000 | 1,536,322 | 326 | 3,431 | 452 MiB / 559 MiB | 82 MiB @ 145k | Sliding-window `getdata`, zero-sort k-way compaction (-164 MiB HWM), obsolete segments unlinked. |
| 03 | [bench-03-par-scripts.log](bench-03-par-scripts.log) | 1 -> 180,000 | 3,142,019 | 309 | 5,408 | 509 MiB / 620 MiB | 136 MiB @ 175k | 8-core `std.tasks.par_map` script verification (~2x faster 125k->177k), tiered base segment preserved. |
| 04 | [bench-04-resume-180k-300k.log](bench-04-resume-180k-300k.log) | 179,936 -> 198,000 | ~3.5M | 27 -> 39 | 5,609 -> 7,553 | 466 MiB / 756 MiB | 166 MiB @ 194k | First resumable IBD from `MANIFEST` + BIP34/IsFinalTx/BIP68/sigops wired + auto-reconnect. |
| 05 | [bench-05-multipeer.log](bench-05-multipeer.log) | 197,293 -> 209,000 | 2,373,732 | 28 -> 43 | 5,711 -> 9,778 | 643 MiB / 970 MiB | ~230 MiB @ 209k | Multi-peer `epoll` (`Poll.Live`) + `Dns.Live` seed discovery. Immediate +74% burst jump. |
| 06 | [bench-06-overnight.log](bench-06-overnight.log) | 208,651 -> 327,180 | ~40M+ | 11 -> 14 | 5,200 -> 5,573 | ~780 MiB anon / 3.0 GiB HWM | 1.3 GiB @ 327k (14.38M UTXOs) | Multi-peer `max_peers=8`. Cleared 1st halving (210k) and BIP34 (227,931). Hung on silent peer during blocking handshake (fixed in Run 07). |
| 07 | [bench-07-resume-327k.log](bench-07-resume-327k.log) | 327,180 -> 388,000 | ~50M+ | 2 -> 8 | 3,155 -> 4,730 | 3.32 GiB / 6.28 GiB (992 MiB anon) | 3.0 GiB @ 387k (32.72M UTXOs) | Added 5s `handshake_timeout` + 10s `HEADER_SYNC_TIMEOUT_NS`; 4h non-stop. Cleared BIP66 DERSIG (363,725) and 2015 UTXO spam attack. |
| 08 | [bench-08-sparse-387k.log](bench-08-sparse-387k.log) | 387,997 -> 440,957 | ~75M+ | 2 -> 4 | 3,330 -> 5,966 | - | 3.6 GiB @ 426k (42.62M UTXOs) | Added sparse cold-segment index (`SPARSE_STRIDE=512`), windowed `hash_to_height`, drained `cs.events`. Cleared BIP65 CLTV (388,381), CSV/BIP68/BIP113 (419,328), 2nd halving (420k). |
| 09 | [bench-09-par-precheck-426k.log](bench-09-par-precheck-426k.log) | 440,957 -> 452,000 | 11,604,325 | 2 | 4,201 (6,158 peak) | 3.63 GiB / 6.73 GiB (673 MiB anon) | 3.8 GiB @ 451k (45.02M UTXOs) | Parallel single-pass `TxPrecheck`. Exposed 168x write amp (50.5 GB written in 1.5h) and `PeerBuf` `memmove` overhead. |
| 10 | [bench-10-tiered-compact.log](bench-10-tiered-compact.log) | 452,717 -> 453,053 | 478,827 | 1 | 2,559 | 2.98 GiB / 4.07 GiB (734 MiB anon) | 3.8 GiB @ 453k (45.26M UTXOs) | Multi-level size-tiered compaction (`MAX_COLD_SEGMENTS=8`) + zero-copy `PeerBuf.off` cursor + O(1) `spend_known`. Exposed head-of-line stalling on `inv`-spamming peers. |
| 11 | [bench-11-hedged-453k.log](bench-11-hedged-453k.log) | 453,257 -> 455,000 | 210,195 | 1 | 1,611 | 3.25 GiB / 3.40 GiB | 3.9 GiB @ 455k (45.85M UTXOs) | Added 3s head-of-line hedging, `notfound` immediate requeue, block-only stall timer, and lazy BIP143/BIP341 sighash cache. |
| 12 | [bench-12-par-decode-utxo.log](bench-12-par-decode-utxo.log) | 455,228 -> 455,752 | ~1.0M | 2 | ~3,500 | 4.62 GiB / 4.64 GiB (937 MiB anon) | 4.0 GiB @ 455k | Added 8-core `par_map` P2P checksum + `Block.decode_exact` + `get_cold_batch` parallel cold lookups + IPv4-only DNS seeds. |
| 13 | [bench-13-inplace-topup.log](bench-13-inplace-topup.log) | 456,409 -> 459,500 | 5,716,911 | 2 | 4,949 | 3.1 GiB / 4.5 GiB | 4.1 GiB @ 459k (47.39M UTXOs) | Added in-place peer top-up (without dropping healthy peers or `raw_reorder`) and post-compaction stall timer reset. |
| 14 | [bench-14-batch8-undo-fix.log](bench-14-batch8-undo-fix.log) | 459,593 -> 642,805 | 347,450,665 | 6 | 11,459 | 5.23 GiB / 9.29 GiB (846 MiB anon) | 5.9 GiB @ 635k (66.44M UTXOs) | **8.4h uninterrupted run.** Fixed O(288*block) `BlockUndo` deep-clone bug + 8-block batched `verify_script_batch`. Cleared BIP141 SegWit (481,824) and 3rd halving (630,000). Write amp down >5x (0.87 MB/block). |
| 15 | [bench-15-pipeline.log](bench-15-pipeline.log) | 642,805 -> 647,602 | 10,385,505 | 3 | 7,799 (21,415 peak) | 6.06 GiB / 6.78 GiB (1.67 GiB anon) | 6.0 GiB @ 647k (66.85M UTXOs) | Cross-block script verification pipeline (`std.sync.Channel` + `fork`). User CPU jumped from 44% to 76%; exposed 40-70s single-threaded `flush()` stalls. |
| 16 | [bench-16-bg-compact-o1-flush.log](bench-16-bg-compact-o1-flush.log) | 647,490 -> 673,201 | 55,237,864 | 5 -> 6 | 12,240 -> 12,985 | 5.62 GiB / 9.58 GiB (1.52 GiB anon) | 7.7 GiB @ 673k (73.15M UTXOs) | Inline `<=34B` `ScriptBuf` + background compaction with delta replay + O(1) cold-segment flush + top-up at `<=6`. Saturated 8 cores (88% busy, 0.55 MB/block write amp); OOM-killed during 7.7 GB full compaction due to duplicate `file_buf` (fixed in Run 17). |
| 17 | [bench-17-streaming-compact.log](bench-17-streaming-compact.log) | 672,983 -> 698,303 | 45,153,094 | 4 -> 5 | 8,589 -> 9,277 | 3.74 GiB / 9.30 GiB (979 MiB anon + 2.59 GiB swap) | 7.2 GiB @ 698k (75.01M UTXOs) | Constant-RAM (2 MiB) streaming compaction completed 5.7 GB `seg_4508.bin` with zero OOM. Stopped manually due to swap/page-cache pressure from untrimmed `HeaderChain.index` + `HOT_LIMIT=2M`. |
| 18 | [bench-18-wseg2-blood025.log](bench-18-wseg2-blood025.log) | 698,303 -> 715,407 | 28,927,741 | 4 -> 8 | 8,965 (13,865 peak) | 5.76 GiB / 5.83 GiB (911 MiB anon + 203 MiB swap) | 7.2 GiB @ 715k (78.10M UTXOs) | `blood 0.0.25` + `WSEG0002` O(1) hash-indexed compressed cold segments (read-v1/write-v2) + `BLOODMONEY_MEM_MB=512` + `HeaderChain.trim_index()` + `BLOOD_THREADS=6`. Anon+swap dropped 2.62 GiB vs Run 17; **cleared Taproot activation (`709,632`)**. |
| 19 | [bench-19-auto-tuned.log](bench-19-auto-tuned.log) | 715,239 -> 758,702 | 75,355,866 | 5 | 9,951 | - | ~7.9 GiB @ 758k (84.33M UTXOs) | Auto-tuned `BLOODMONEY_MEM_MB` (10% `MemAvailable`) and `cores - 2` threads. Hit `OP_SUCCESSx` `CleanStack` bug at mainnet block `758,750`. |
| 20 | [bench-20-debug-758k.log](bench-20-debug-758k.log) | 758,694 -> 758,741 | 62,209 | 2 | 3,350 | - | ~7.9 GiB @ 758k (84.33M UTXOs) | Exact IBD error-variant logging confirmed `ScriptError.CleanStack` on BIP342 `OP_SUCCESSx` in block `758,750`. |
| 21 | [bench-21-op-success-fix.log](bench-21-op-success-fix.log) | 758,694 -> 764,200 | 9,939,485 | 4 | 7,655 | - | ~7.9 GiB @ 764k (83.80M UTXOs) | Fixed `OP_SUCCESSx` early-return parity + BIP342 Tapscript validation weight budget + enabled all 126 `#CONTROLBLOCK#`/`#TAPROOTOUTPUT#` Core Tapscript vectors. |
| 22 | [bench-22-bloom.log](bench-22-bloom.log) | 766,407 -> 788,000 | 44,821,004 | 4 | 8,624 (16,666 interval) | - | ~8.5 GiB @ 788k (89.58M UTXOs) | Added in-RAM non-base Bloom filters + `std.ReadMap.advise` (`Sequential`/`Random`/`DontNeed`) + interval `blk/s` & `tx/s` logging. `perf --symbols` confirmed ~80% CPU in `libsecp256k1` + ~8.5% in Blood AVX2 SHA-256. |
| 23 | [bench-23-wseg3.log](bench-23-wseg3.log) | 788,033 -> 870,803 | 286,933,457 | 2 -> 3 | 10,650 (17,036 interval) | 3.5 GiB RSS | 18 GiB @ 870k (185.91M UTXOs) | **7.5h overnight run.** `WSEG0003` per-txid grouped cold segments. Cleared **4th halving (`840,000`)** and the entire Ordinals/Runes UTXO explosion (89M -> 186M UTXOs). Stopped by `earlyoom` `SIGTERM` when host `MemAvailable` crossed <10% (fixed in Run 24). |
| 24 | [bench-24-to-tip.log](bench-24-to-tip.log) | 872,497 -> 877,200 | 13,363,951 | 1 -> 2 | 6,355 (8,934 interval) | 5.15 GiB / 5.32 GiB (1.37 GiB anon, 44 KiB swap) | 19.1 GiB @ 877k (186.58M UTXOs) | Added graceful `SIGINT`/`SIGTERM` flush (`std.sys.Signals.Live`) + dynamic `/proc/meminfo` `MemAvailable` hot-limit throttling (`<18%` -> 100 MiB). Cleanly flushed `seg_5225.bin` on `Ctrl-C` swap to `WSEG0004`. |
| 25 | [bench-25-wseg4.log](bench-25-wseg4.log) | 877,200 -> **981,752 (tip!)** | 365,750,448 | 4 -> 5 | 12,355 -> 15,539 (30,602 peak) | 5.0 GiB RSS | **12.0 GiB @ tip** (160.91M UTXOs) | **Reached mainnet chain tip (`ASSUMEVALID=0`)!** `WSEG0004` rolled over 100%, caught BIP146 `NULLFAIL` policy-vs-consensus bug at block `970,538` (`4b7f940`), auto-compacted 5 segments into 1 `WSEG0004` base segment in `132.5s`, and entered live follow mode. |

## Cold-segment format evolution (`WSEG0001` -> `WSEG0004`)

Measured from live mainnet segment headers at ~186M live UTXOs:

| Format | Measured B/UTXO | Data B/UTXO | Index B/UTXO | Lookup | Est. @ 186M UTXOs | Key changes |
|---|---|---|---|---|---|---|
| `WSEG0001` | ~98-102 B | ~88-92 B | ~10 B (offset + sparse) | O(log N) | ~18.5 GB | Sorted array, uncompressed scripts and values |
| `WSEG0002` | ~98-104 B | ~74-78 B | ~24-26 B (per-output hash) | O(1) | ~18.8 GB | O(1) partitioned hash index + Core compressed scripts |
| `WSEG0003` (`seg_5056`, pre-`3ecdfc1`) | 88.0 B | 63.0 B | 25.0 B (`live_total` buckets) | O(1) | ~16.4 GB | Per-`txid` grouped records + per-`txid` hash keys |
| `WSEG0004` (`seg_5231`, live) | **71.6 B** | **54.8 B** | **16.8 B** (`written_txs` buckets) | O(1) | **~13.3 GB** | Per-`txid` `base_slot` + `CompressAmount` + exact `written_txs` hash sizing |

- `WSEG0004` vs `WSEG0003` (`seg_5056`): **~18.6% smaller** (`-16.4 B/UTXO`, ~3.1 GB saved at 186M UTXOs).
- `WSEG0004` vs `WSEG0001` / `WSEG0002`: **~28-30% smaller** (~5.5 GB saved at 186M UTXOs) while retaining O(1) single-probe lookups.

## Containerized Xeon Runs (Archival Zstd + Electrum `ShIndex`)

All runs below are on a shared Linux x86_64 host (Intel Xeon E-2286G 6C/12T @ 4.0 GHz, AVX2 + ADX/BMI2, no `sha_ni`, 62 GiB RAM, ~60-75% baseline CPU load from other host workloads before `bloodmoney`). Deployed in a hardened rootless container (`cpus: 4.0`, `BLOODMONEY_THREADS=4`, `BLOODMONEY_ARCHIVE=1` Zstd on HDD, `utxo/` + `shindex/` on SATA SSD, `BLOODMONEY_ELECTRUM_TCP`, `BLOODMONEY_STRATUM_TCP`, local clearnet peer + IPv4 DNS seeds, `blood 0.0.25`, Clang 18.1.3, `--opt 3 --symbols`, static `libsecp256k1 0.6.0 -O3 -march=native`).

### Fragmented Bringup (Runs 26-30) & Clean Run (Run 31)

| Run | Commit | Heights | Mode / Limits | blk/s | tx/s | RES (anon / mmap) | Disk (`utxo` / `shindex` / `blocks`) |
|---|---|---|---|---|---|---|---|
| 26 | `3bef118` | 0 -> ~225,391 | `ASSUMEVALID=0`, `MEM_MB=1024`, `12G` | 65 (180k-225k) | - | 938 MiB | 202 MiB / 925 MiB / 4.2 GiB |
| 27 | `3bef118` | 0 -> 668,823 | `ASSUMEVALID=982146`, `MEM_MB=4096`, `12G` | 1,625 -> 10 | ~36,000 avg | 5.1 GiB (2.0G / 3.1G) | 6.3 GiB / 57 GiB / 242 GiB |
| 28 | `85fd7f5` | 668,823 -> 812,882 | `ASSUMEVALID=982146`, `MEM_MB=4096`, `12G` | ~11.1 | ~25,000 avg | 6.5 GiB (2.2G / 4.3G) | 6.1 GiB / 84 GiB / 356 GiB |
| 29 | `475f9a6` | 812,882 -> 895,755 | `ASSUMEVALID=982146`, `MEM_MB=4096`, `12G` | 9.9 avg / 12.4 peak | ~35,000 - 50,000 | 5.8 GiB (1.8G / 4.0G) | 9.9 GiB / 88 GiB / 391 GiB |
| 30 | `1231213` | 895,755 -> **982,229** | `ASSUMEVALID=982146`, `MEM_MB=4096`, `12G -> 22G` | 9.7 -> 16.2 -> 9.9 | ~25,000 -> ~40,000 | 7.9 GiB (1.5G / 6.4G) | 11 GiB / 124 GiB / 553 GiB |
| 31 | `0d3c9f0` | **0 -> 982,319** | `ASSUMEVALID=982146`, `MEM_MB=4096`, `22G` | 1,240+ -> ~10 | - | **5.5 GiB** (282M mmap) | **11 GiB** / **129 GiB** / **564 GiB** |

**Run Notes (Xeon):**
- **Run 26 (`3bef118`):** Initial 8-block cross-block UTXO prefetch run. `perf` confirmed crypto-bound: **51.3%+** `libsecp256k1`, **9.1%** SHA-256 (`4.6%` AVX2 / `4.5%` scalar), **1.6%** kernel. Stopped to switch to `ASSUMEVALID` + `MEM_MB=4096`.
- **Run 27 (`3bef118`):** Fresh `assumevalid` run (~4.5h to 668k). `perf` exposed **13.1% kernel syscall overhead** (`entry_SYSCALL` / `sysret` / `filemap_read`) from per-entry `pread`s during `ShIndex` compaction (`6.4%`), plus `14.6%` SHA-256 and `6.5%` parallel Zstd.
- **Run 28 (`85fd7f5`):** Contiguous slab reads per partition (`85fd7f5`) + skip `OP_RETURN`/`>10KB` (`79f6eb1`) + 150M-tx merge cap (`b38ff45`). `perf` confirmed kernel syscall overhead dropped from `13.1%` to `< 1.0%`; CPU became 30% SHA-256 + 15.3% Zstd + 10.6% `std.Map`.
- **Run 29 (`475f9a6`):** Inline `<=34B` `ScriptBuf` (`5b0f5e0`) + single-probe hot UTXO + skip IBD `BlockUndo` cloning (`18e2ac2`) + BIP152 compact blocks + fee estimator. Clear throughput jump + `-400 MiB` anon RAM; `perf` during flush isolated `8.28%` `std.reindex_index`.
- **Run 30 (`1231213`):** 64-sharded `utxo.hot` (`e1c47a8`) + pre-sized maps (`e499a94`) + flat `WitnessStack` blob (`1231213`) + persisted `undo.bin` (`c3d69db`). Raising cgroup limit `12G -> 22G` eliminated `seg_128.bin` `mmap` page-cache eviction and jumped active CPU from `1.08` to `1.85` cores (`reindex_index` cut `8.28% -> 3.19%`). Reached tip `982,229` (~12.8h across restarts) and served Electrum 1.4 live.
- **Run 31 (`0d3c9f0`):** Clean uninterrupted `0 -> 982,319` archival Zstd + Electrum `ShIndex` IBD (~14h 30m wall time including tip compaction, IBD catch-up loop, and background live `ShIndex` compaction; plus BIP133 `feefilter`, BIP339 `wtxidrelay`, and `in/s` + `MB/s` logging). Zstd archival `blocks/` (`564 GiB`) is ~38% smaller than uncompressed Core blocks (~905 GiB). Electrum 1.4 smoke test at tip: `server.version` `2.8 ms`, `headers.subscribe` `1.0 ms`, `mempool.get_fee_histogram` `10.0 ms`, `estimatefee(6)` `8.2 ms`.

### `perf` Evolution Summary (Under `ASSUMEVALID=982146`)

| Bottleneck | `3bef118` (Run 27) | `85fd7f5` (Run 28) | `475f9a6` (Run 29, flush) | `1231213` (Run 30, `22G`) | Fix / Outcome |
|---|---|---|---|---|---|
| Kernel syscall entry/exit (`entry_SYSCALL` / `sysret`) | **13.1%** | **< 1.0%** | **< 1.0%** | **< 1.0%** | Eliminated by contiguous partition slab reads (`85fd7f5`) |
| Private anon heap (`RES - SHR`) | ~2.0 GiB | ~2.2 GiB | 1.8 GiB | **1.5 GiB** | `-700 MiB` via inline `ScriptBuf` + flat `WitnessStack` + 64-sharded `utxo.hot` |
| `std.Map` `reindex_index` | 3.2% | < 1.0% | 8.3% (flush) | **3.19%** | Cut >2.5x via `e499a94` + `e1c47a8`; `std.seek` dropped `< 1.0%` |
| SHA-256 (`scalar` + `avx2*`) | 14.6% | 30.0% | 20.2% | 14.0% | Expected #1 on Coffee Lake (no `sha_ni`) |
| Zstd compression (`par_map`) | 6.5% | 15.3% | 6.9% | 4.8% | Already parallelized across workers |

## Raspberry Pi 5 (`aarch64`, 8 GiB RAM, NVMe)

Runs on `pi-bitcoin` (Raspberry Pi 5, ARM Cortex-A76 4C, 8 GiB RAM, 917 GiB NVMe, Clang 19, `--opt 3 --symbols`, IPv4 DNS seeds, auto-tuned defaults with `BLOODMONEY_THREADS`/`BLOODMONEY_MEM_MB`/`BLOODMONEY_MAX_PEERS` unset). Runs 32-33 used `blood 0.0.25`; Run 34+ uses `blood 0.0.30` (with ARMv8 HW SHA-256 `__blood_sha256_arm`).

| Run | Commit | Log file | Mode | Heights | Txs | Wall Time | Avg / Peak tx/s | RES | Disk |
|---|---|---|---|---|---|---|---|---|---|
| 32 | `c9458b2` | [bench-32-pi5-archival-electrum.log](bench-32-pi5-archival-electrum.log) | Archival Zstd + Electrum + Stratum | **0 -> 982,219** | 1,506,383,427 | **18h 06m** | **23,254** / 54k | **3.21 GiB** | **697 GiB** (`11G` utxo / `123G` sh / `564G` blk) |
| 33 | `c1af20a` | [bench-33-pi5-assumeutxo-965k.log](bench-33-pi5-assumeutxo-965k.log) | AssumeUTXO Mode 1 (Pruned) | **965,000 -> 982,382** | 77,521,511 (+165.7M coins) | **29m 27s** (30m 41s w/ compact) | **52,501** / **92,372** | ~2.5 GiB | **11 GiB** (`utxo` + `headers.bin`) |
| 34 | `3d96b67` / `30e4950` | *(live bench)* | `BLOODMONEY_MODE=pruned` (AssumeUTXO `unix://`) | **965,000 -> 982,679** | ~79M (+165.7M coins) | **35m 16s** active | ~45k avg | ~2.5 GiB | **11 GiB** (`utxo` + `headers.bin`) |
| 35 | `8a30d94` -> `389e9d8` | *(stopped at 634k)* | `BLOODMONEY_MODE=explorer` (`WSEG0005` + `SHX` + `SHSEG004`) | **0 -> 634,158** | ~541M (`204.7M` in 535k->634k) | `56m` to 445k; `2h 14m` for 535k->634k | **54.4k** (0->445k) / **25.4k** (535k->634k) | ~4.6 GiB | **231 GiB** (`205G` blk / `22G` sh / `4.4G` utxo) |

**Run Notes (Raspberry Pi 5):**
- **Run 32 (`c9458b2`):** Clean uninterrupted `0 -> 982,219` genesis-to-tip archival Zstd + Electrum `ShIndex` + Stratum Local IBD (`ASSUMEVALID=981752`, auto `threads=3/4`, `mem_mb=1584`, `peers=8->16`). Breakdown: 79s headers + 18h 04m blocks + 56.4s tip compaction (`160,824,768` live UTXOs into 1 `WSEG0004` segment). `perf` at height `289k`: `31.4%` Zstd, `10.2%` ARMv8 HW SHA-256, `6.7%` `connect_block`, `0%` `reindex_index` / allocator / syscalls.
- **Run 33 (`c1af20a`):** Cold AssumeUTXO bring-up on a Pi 5 in under 30 minutes (`ASSUMEVALID=981752`, auto `threads=3/4`, `mem_mb=1646`, `peers=8->16`). Breakdown: `36.2s` multi-peer headers (`27,156 hdr/s`) + `2m 34s` SSH-streamed `BLOODMONEY_LOAD_UTXO=-` (`mainnet-965000-utxos.dat`, 8.82 GiB, zero temp file on Pi, peak `1.22M coins/s` / `66.7 MiB/s`, verified Core `hash_serialized_3` `4a8d7943...`) + `26m 17s` delta IBD (`17,382` blocks with 3-stage overlapped pipeline `35f899a`, peaking `92,372 tx/s` / `147,340 in/s` / `29.2 MB/s` / `18 blk/s`, full `libsecp256k1` verification after `981,752`) + `73.7s` one-shot tip compaction (`160,841,035` live UTXOs).
- **Run 34 (`3d96b67` / `30e4950`, `blood 0.0.30`):** Tested `unix://` socket `utxo.dat` streaming (`1m 56s`, `1.62M coins/s`, `88.5 MiB/s` line rate over GbE, zero copy on Pi disk) + 2-pass `madvise(MADV_WILLNEED)` cold-UTXO prefetcher (`getpagesize()`-aligned for Pi 5's 16 KiB `kernel_2712.img` pages, +75% cold-start speedup from `5 -> 9 blk/s`) + RAM-aware `BLOODMONEY_STAGE_MB` (`0` below 8 GiB `MemAvailable` to protect `WSEG0005` page cache).
- **Run 35 (`8a30d94` -> `f6762df` -> `83ce17c` -> `389e9d8`, `blood 0.0.30`):** Clean `BLOODMONEY_MODE=explorer` IBD with auto `threads=4/4` (`5a8ea8a`), `mem_mb=2143` (33% `MemAvailable`), height-ordered `WSEG0005` (`b36a229`, cut Pi 5 major page faults `-51%` and NVMe reads `-32%`), `MADV_PAGEOUT` on completed IBD files (`005bd3c`), `Map.push_entry` in `ShIndex` (`f6762df`), per-`txid` grouped `utxo.hot` (`83ce17c`), and Batch `N+1` `madvise(MADV_WILLNEED)` overlap (`e0e144e`). Reached height `445,738` in `56m` (`avg 54,446 tx/s`, peaking `146k tx/s` / `68.2 MB/s`), and sustained `25,423 tx/s` avg (`32.3k` peak, `91-93%` RAM UTXO hit rate, `66.0M` live UTXOs across 3 cold segments) from `535k -> 634,158` (`204.7M` txs in `2h 14m`) before stopping voluntarily to dogfood AssumeUTXO Phase 2 explorer backfill. `perf` at height `470k` after `83ce17c`: `Map.remove_slow`, `std.seek`, and `Eq_for_OutPointKey` all dropped `< 1.0%` (down from `15.15%` + `3.39%` + `1.90%`), leaving a completely flat profile (`8.41%` `prefetch_one_block_all`, `8.39%` Zstd, `5.06%` `bloom_may_contain`, `3.88%` bg `ShIndex` compaction, `2.87%` `__blood_sha256_arm`, `< 3%` kernel).

## Running a benchmark (logging live to `logs/`)

```sh
cd ~/workspace-mut/bloodmoney
BLOODMONEY_CHAIN=mainnet \
BLOODMONEY_DNS_SEEDS=1 \
BLOODMONEY_DATADIR=/tmp/bloodmoney-bench \
BLOODMONEY_PROGRESS_EVERY=500 \
BLOODMONEY_ASSUMEVALID=0 \
nice -n 10 ionice -c 2 -n 7 ./target/bloodmoney 2>&1 | tee logs/bench-next.log
```
