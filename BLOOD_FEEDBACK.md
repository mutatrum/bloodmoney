# Blood Language Feedback Log

Running notes of real-world friction, compiler gaps, and doc mismatches encountered while building `bloodmoney` on `blood 0.0.23` through `0.0.25` (Linux x86_64, Clang 18.1.8).

## 1. `layer` with `let` + `defer` rejected (`unsupported construct: layer_step`)
- **Where:** `bloodtest/sigs.blood`
- **Docs vs. compiler:** `docs/guide/effects.md` states that layers may bind `let` steps and register `defer`/`errdefer` cleanup calls. Writing:
  ```blood
  pub layer Sigs.Secp(): Sigs needs { SecpNative } fails { SecpError } {
      let ctx: SecpContext = SecpContext.open()?
      defer ctx.close()
      ...
  }
  ```
  fails with `[contract] unsupported construct: layer_step`.
- **Workaround:** Open `SecpContext` in the caller, `defer ctx.close()` there, and pass it as a borrowed layer parameter: `pub layer Sigs.Secp(ctx: SecpContext): Sigs`.

## 2. Missing `std.Hash` and `std.SipHash` impls for fixed byte arrays (`[u8; N]`)
- **Where:** `bloodline/chain.blood`
- **Issue:** `[u8; 32]` (hashes, txids, pubkeys) does not implement `std.Hash` or `std.SipHash`, so `Map<[u8; 32], V>` and `std.SecureMap<[u8; 32], V>` are rejected (`trait_impl`). Similarly, `Vec<[u8; 32]>` cannot participate in `@derive(std.Show)`.
- **Workaround:** Key `HeaderChain.index` by `uint.U256` instead of `[u8; 32]`, and drop `std.Show` from structs holding `Vec<[u8; 32]>`.

## 3. Linear FFI destructor ergonomics (`LinearAtExit`)
- **Where:** `bloodtest/secp.blood`
- **Issue:** Passing a `linear` handle to an `extern service` destructor (`secp256k1_context_destroy`) does not consume it, even with `move ctx`, resulting in `[lower] unsupported ownership: BIR ownership rule LinearAtExit`.
- **Workaround:** Destructure the linear struct immediately after the C destructor call (`let SecpContext { raw } = ctx; let _ = raw`), matching `pkg/secp256k1/secp256k1.blood`.
- **Suggestion:** Either allow `move` on `extern` parameters to consume linear values, or add a hint on `LinearAtExit` pointing to struct destructuring.

## 4. `assert a == b` loses value diff when called inside a test helper function
- **Where:** `bloodtest/core_vectors_tests.blood` (`run_script_tests_file`)
- **Issue:** When `assert a == b` fails directly inside a `test "..."` block, `blood test` prints the formatted left/right diff. When `assert a == b` fails inside a helper function called by a test, it only reports `blood trap: assertion_failed at file:line` without printing the operands.
- **Workaround:** Return a diagnostic `str` from test helpers and run `assert status == "ok"` inside the `test` block.

## 5. Multi-error `catch` re-propagation syntax (`_ => ?` only)
- **Where:** `pulse/chainstate.blood` (`ChainState.connect_block`), `bloodbank/store.blood`, `veins/ibd.blood` (`ibd_sync_from_addr`)
- **Issue:** `try expr` only wraps single-failure calls into `Result<T, E>`. When mapping one error type (`StoreError -> ConnectError.Store`) while propagating another (`std.sys.IoError`), writing `std.sys.IoError { .. } => ?` is a syntax error (`expected _ => ?`), forcing explicit enumeration of every variant of the mapped enum error before `_ => ?`. Similarly, in a reconnect retry loop that wants to conditionally re-fail `std.sys.IoError` on the final attempt (`if attempt >= max { fail e }`), there is no typed whole-error binding (`e: std.sys.IoError => ...`), forcing the final attempt to be duplicated outside the `try/catch`.
- **Suggestion:** Allow `E { .. } => ?` or typed whole-error binding (`e: E => fail e`) in `catch` arms without listing every variant or reconstructing struct fields.

## 6. `Option<linear T>` in `if opt is .Some(v)` diagnostic hint
- **Where:** `bloodbank/store.blood` (`GenUtxoStore.compact`)
- **Issue:** Writing `if merged_opt is .Some(merged) { kept.push_linear(move merged) }` borrows `merged_opt` and emits `view_escapes` hints suggesting `.clone()` or `from {}` (which do not apply to linear types).
- **Workaround:** Use `match move merged_opt { .Some(merged) => ..., .None => {} }`.
- **Suggestion:** When `view_escapes` involves a `linear` value bound by `if opt is .Some(v)`, hint `match move opt { .Some(v) => ... }`.

## 7. Lint friction on best-effort cleanup (`silent_try_discard` / `empty_catch_swallow`)
- **Where:** `bloodbank/store.blood` (`close_map_quiet`, `remove_file_quiet`, `create_dir_if_missing`)
- **Issue:** Best-effort cleanup calls (closing an `mmap` on an error path, removing an already-obsolete file, `create_dir` when directory may already exist) trigger `silent_try_discard` on `let _ = try f()` and `empty_catch_swallow` on `catch { E { .. } => {} }`.
- **Workaround:** Return a dummy `bool` from `try { f()?; true } catch { E { .. } => false }` and bind `let _ = ok`.

## 8. `shareable service` + non-`Shareable` layer parameter (`layer_service_mismatch`)
- **Where:** `bloodtest/sigs.blood` (`pub shareable service Sigs`, `pub layer Sigs.Secp`)
- **Issue:** Making `service Sigs` `shareable` so it can be called inside `std.tasks.par_map` failed on `layer Sigs.Secp(ctx: SecpContext)` with a generic `layer_service_mismatch` error, without pointing out that the parameter `SecpContext` (a `linear` FFI handle) does not satisfy `Shareable`.
- **Workaround:** Expose `SecpContext.handle(ctx) -> u64` and pass `ctx_raw: u64` to `Sigs.Secp(ctx_raw)` while keeping `SecpContext` linear with `defer ctx.close()` in the caller.
- **Suggestion:** Have `layer_service_mismatch` call out which layer parameter or captured binding fails the `Shareable` bound.

## 9. Upstream Issues Filed (`anomalyco/blood`)
- **Open:**
  - `#9705`: Move captures in `fork {}` (needed for ergonomic channel/owned-value handoff into background tasks).
  - `#9708`: `Map.get_mut` / `mut` pattern bindings for in-place map value mutation without remove/re-insert.
  - `#9753`: `pkg/secp256k1` missing `extrakeys` (`XOnlyPublicKey`, tweak/tweak-check), `schnorrsig` (`secp256k1_schnorrsig_verify`), and shareable read-only verifier ergonomics (once landed, `bloodmoney` can drop its custom `libsecp256k1` FFI shim).
- **Closed (already implemented in `blood 0.0.25`, verified and adopted in `bloodmoney`):**
  - `#9706`: `std.ReadMap.advise(m, std.MmapAdvice)` already exists (`Sequential`/`Random`/`DontNeed` now used in `bloodbank/store.blood`).
  - `#9707`: AVX2 SHA-256 (`__blood_sha256_avx2*`) is already built into the Blood runtime (confirmed via `perf` at ~8.5% total IBD cycles).
  - `#9709`: `blood build --symbols` already exists and preserves full Blood function names + DWARF line tables at `--opt 3`.



