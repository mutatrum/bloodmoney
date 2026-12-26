# bloodmoney Benchmark Log Index

All runs on `akhenaten` (Linux x86_64, 8 vCPUs, 15 GiB RAM, Clang 18.1.8, `blood 0.0.23`, `--opt 3`, mainnet peer `95.168.173.100:8333`, `verify_scripts=true` with `libsecp256k1`).

| Run | Log file | Heights | Txs | Avg blk/s | Avg tx/s | VmRSS / VmHWM | Active UTXO disk | Notes |
|---|---|---|---|---|---|---|---|---|
| 01 | [bench-01-baseline-0-177k.log](bench-01-baseline-0-177k.log) | 500 -> 177,500 | 2,931,443 | 244 | 4,044 | 468 MiB / 723 MiB | ~108 MiB @ 150k (318 MiB w/ unlinked old segs) | Baseline: stop-and-wait 32-block `getdata`, full-sort compaction, single-threaded scripts. Cleared BIP30 + P2SH (173,805). |
| 02 | [bench-02-sliding-kway.log](bench-02-sliding-kway.log) | 1 -> 146,000 | 1,536,322 | 326 | 3,431 | 452 MiB / 559 MiB | 82 MiB @ 145k (old segs unlinked) | Sliding-window `getdata` (~1.7x faster 0->100k), zero-sort k-way compaction (-164 MiB peak VmHWM, no visible stall at 853k UTXOs), obsolete segments unlinked cleanly. |
| 03 | [bench-03-par-scripts.log](bench-03-par-scripts.log) | 1 -> 180,000 | 3,142,019 | 309 | 5,408 | 509 MiB / 620 MiB | 136 MiB @ 175k (tiered base 92M + 34M + 11M) | 8-core `std.tasks.par_map` script verification (~2x faster 125k->177k; 542s vs 725s at 177k), tiered base segment preserved cleanly. |
| 04 | [bench-04-resume-180k-300k.log](bench-04-resume-180k-300k.log) | 179,936 -> 198,000 | ~3.5M | 27 -> 39 | 5,609 -> 7,553 | 466 MiB / 756 MiB | 166 MiB @ 194k (2.03M UTXOs) | First resumable IBD from `MANIFEST` + BIP34/IsFinalTx/BIP68/sigops wired + auto-reconnect recovered 5 peer drops cleanly (Satoshi Dice era, ~206 tx/blk). |
| 05 | [bench-05-multipeer.log](bench-05-multipeer.log) | 197,293 -> 209,000 | 2,373,732 | 28 -> 43 | 5,711 -> 9,778 | 643 MiB / 970 MiB | ~230 MiB @ 209k (2.89M UTXOs) | Multi-peer `epoll` (`Poll.Live`) + `Dns.Live` seed discovery (32 seeds, `peers=3`, pruned peer auto-filtered). Immediate +74% burst jump over single-peer. |
| 06 | [bench-06-overnight.log](bench-06-overnight.log) | 208,651 -> 327,180 | ~40M+ | 11 -> 14 | 5,200 -> 5,573 | ~780 MiB anon / 3.0 GiB HWM | 1.3 GiB @ 327k (14.38M UTXOs: 1005M base + 258M) | Multi-peer `max_peers=8`, `HOT_LIMIT=400k`. Cleared first halving (210k) and BIP34 (227,931). Hung at 03:46 on silent peer during blocking handshake (fixed with 5s `handshake_timeout`). |
| 07 | [bench-07-resume-327k.log](bench-07-resume-327k.log) | 327,180 -> 388,000 | ~50M+ | 2 -> 8 | 3,155 -> 4,730 | 3.32 GiB / 6.28 GiB (992 MiB anon) | 3.0 GiB @ 387k (32.72M UTXOs: 2.2G base + 831M + 17M) | Added 5s `handshake_timeout` + 10s `HEADER_SYNC_TIMEOUT_NS`; ran 4h non-stop with zero hangs. Cleared BIP66 DERSIG (363,725) and 2015 UTXO spam attack. |
| 08 | [bench-08-sparse-387k.log](bench-08-sparse-387k.log) | 387,997 -> 440,957 | ~75M+ | 2 -> 4 | 3,330 -> 5,966 | - | 3.6 GiB @ 426k (42.62M UTXOs @ 440k) | Added sparse cold-segment page index (`SPARSE_STRIDE=512`), windowed `hash_to_height`, drained `cs.events`, and 60s byte-level stall timer. Cleared BIP65 CLTV (388,381), CSV/BIP68/BIP113 (419,328), and second halving (420,000). |
| 09 | [bench-09-par-precheck-426k.log](bench-09-par-precheck-426k.log) | 440,957 -> 452,000+ (running) | 11.6M+ | 2 | 4,131 -> 4,881 (6,158 peak) | 3.63 GiB / 6.73 GiB (673 MiB anon) | 3.8 GiB @ 451k (45.02M UTXOs: 3.4G base + 350M + 19M) | Parallel single-pass `TxPrecheck` (`par_map` txid/wtxid/weight/legacy-sigops) + peer replenish at `<= 3`. `RssAnon` down 320 MiB vs Run 07; heading toward BIP141 SegWit (481,824). |

## Running the next benchmark (logging live to `logs/`)

```sh
cd ~/workspace-mut/bloodmoney
BLOODMONEY_CHAIN=mainnet \
BLOODMONEY_PEER=95.168.173.100:8333 \
BLOODMONEY_DNS_SEEDS=1 \
BLOODMONEY_MAX_PEERS=8 \
BLOODMONEY_HOT_LIMIT=400000 \
BLOODMONEY_MAX_RECONNECTS=50 \
BLOODMONEY_DATADIR=/tmp/bloodmoney-bench \
BLOODMONEY_MAX_BLOCKS=0 \
BLOODMONEY_BATCH_WINDOW=16 \
BLOODMONEY_PROGRESS_EVERY=1000 \
stdbuf -oL ./target/bloodmoney | tee logs/bench-10-next.log
```

`stdbuf -oL ... | tee logs/bench-10-next.log` flushes every progress line immediately so the log can be watched live while it runs.
