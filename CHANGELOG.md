# Changelog

## [v1.2.4]
- **Fix exponential SQL blowup & `E2BIG` in `rewrite_sqlite_db()`**: Replaced the nested `CASE WHEN $_expr = ...` chain (which expanded by `4^7 = 16,384x` per column, stalled `mksh` for ~107s on `databases/manager`, and exceeded Android's 128 KB `MAX_ARG_STRLEN` in `/system/bin/printf`) with flat, one-line per-form `UPDATE` statements using exact `=` / `instr()` `WHERE` guards streamed via heredocs. This eliminates false prefix counts in `total_changes()`, adds whitespace delimiter handling (`char(10)`, `char(13)`, `char(9)`), and logs a note when binary matches yield 0 `TEXT` row updates.
- **Harden `sqlite3` CLI invocation**: Passed `-batch -noheader -init /dev/null` to `sqlite3` and `.headers off` / `.mode list` inside the SQL script so custom `.sqliterc` or TTY box formatting cannot break schema/column parsing.
- **Fix bundled ARM64/ARM32 static `sqlite3` Bionic TLS abort**: Added a native `.tdata` ELF alignment unit (`.p2align 6` for `arm64-v8a`, `.p2align 5` for `armeabi-v7a`) in `scripts/build_sqlite3.sh` so static Android NDK builds satisfy Bionic's `PT_TLS` alignment (`>= 64` on ARM64, `>= 32` on ARM32) and `skew == 0` checks even when Clang defaults to `-femulated-tls` at API `< 29`. Added Python ELF `PT_TLS` verification in `build_sqlite3.sh` and `.github/workflows/release.yml` (plus `readelf -l` diagnostics in CI).
- **AppOps indented line parsing**: Updated `save_user_perms()` to handle leading whitespace and both inline and multi-line `Uid mode:` blocks so special permissions such as `MANAGE_EXTERNAL_STORAGE` are never missed.
- **Tests**: Extended `tests/test_safety.sh` with `original_apks`/`apk_signatures` Room DB tests, hostile `.sqliterc` testing, a strict external `/usr/bin/printf` arg-length guard (`<= 4096` bytes), flat SQL checks, indented AppOps tests, and an ELF32/ELF64 `PT_TLS` alignment verifier.

## [v1.2.3]
- **Extensionless Room SQLite DB detection**: `rewrite_paths()` now checks all non-sidecar regular files inside `databases/` (skipping `-wal`, `-shm`, `-journal`) by their 15-byte `SQLite format 3` header via `is_sqlite_file()`, catching Room databases such as `databases/manager` alongside `*.db`/`*.sqlite`/`*.sqlite3` in `files/`, `no_backup/`, and `app_webview/`.
- **NUL-safe binary grep & DataStore warnings**: Added `binary_grep_match()` (`tr '\000' '\n' | LC_ALL=C grep -qE`) so Android Toybox `grep` does not stop at the first NUL byte in binary SQLite/WAL/journal files. Added scanning and warnings for binary config files and Jetpack DataStore/protobuf files (`*.preferences_pb`, `*.pb`) containing source user path strings that cannot be safely patched by `sed` or `sqlite3`.
- **Hardened SQLite rewriting**: Classified and skipped virtual tables (`CREATE VIRTUAL TABLE`) and FTS/RTree shadow tables (`_content`, `_segments`, `_segdir`, `_docsize`, `_stat`, `_data`, `_idx`, `_config`, `_node`, `_parent`, `_rowid`) so unsupported tables cannot abort the transaction. Wrapped updates per table in separate `BEGIN; ... COMMIT;` blocks with `.bail off`, `PRAGMA foreign_keys=OFF;`, stderr error logging, and a sentinel `SELECT '__UAS_CHANGED__|' || total_changes();` parser so `PRAGMA busy_timeout` output is never misread as row count.
- **Bundled static Android `sqlite3`**: Added `scripts/build_sqlite3.sh` to download the official SQLite `3.55.0` amalgamation (SHA3-256 verified) and cross-compile static `arm64-v8a` and `armeabi-v7a` binaries into `module/bin/<abi>/sqlite3` during `.github/workflows/release.yml` (verified in the release zip with mode `0755`). Updated `find_sqlite3()`, `hotinstall.sh`, and `scripts/build.sh` for ABI-aware lookup and recursive `bin/` executable packaging.
- **Tests & cleanup**: Added extensionless Room DB + WAL (leading NUL bytes), FTS5 virtual/shadow table, and `.preferences_pb` warning tests in `tests/test_safety.sh`, plus `.sql_err.*` and `.rw_pb.*` cleanup in `sync.sh`.

## [v1.2.2]
- **Permissions, SELinux, and data fidelity**: Always enforce installd cache GID (`+10000`), mode `2771`, and SELinux context on existing `cache`/`code_cache`; preserve distinct per-file SELinux types remapped to the target user's MCS level; probe sibling and cross-user read-only media contexts before falling back to `restorecon`; capture custom runtime permissions (without `.permission.`).
- **Copy fidelity & exclusions**: Always keep `app_webview`, `no_backup`, and `Backup_*` dirs; strip Chromium lock/socket files, GPU/shader caches, and (when FCM toggle is off) `com.google.android.gms.appid.xml` on target copy only. Added optional `Include app cache & code_cache` (`INC_CACHE`) toggle for sync/batch.
- **Hardcoded path & SQLite rewriting**: Rewrite unescaped, JSON-escaped (`\/`), `file://`, `/mnt/user/<src>/emulated/<src>`, `/mnt/pass_through/<src>/emulated/<src>`, CE/DE/media/storage paths, and `/data/data/<pkg>` (when `src=0`) across text configs with binary-file skipping and mode/context preservation. Added safe WAL-checkpointed `TEXT`-column SQLite rewriting via `sqlite3` (never raw `sed`), expanded Android `sqlite3` lookup (PATH, module `bin/`, Termux, root bins), and generalized `/data/media/<src>` symlink repointing.
- **WebUI performance & control alignment**: Cached app labels persistently across users, chunked `ksu.getPackagesInfo()` with frame yields, patched `#pkgList` rows in place, and scoped the `--c` scroll CSS variable to `.m-large-header`. Aligned `optCache`, `optVolatile`, `optFixXml`, and `optExt` labels/summaries with `sync.sh` behavior.
- **Alignment & lifecycle hardening**: Updated fallback version strings (`index.html`, `sync.sh`), hardened lock checks in `customize.sh` (`NUL`-safe/non-zombie), extended `hotinstall.sh` permissions to all module `.sh` scripts and optional `bin/`, filtered `:unlabeled:` SELinux contexts in `inspect.sh`/`sync.sh`, cleaned up new temp file patterns in `sync.sh` `cleanup()`, and updated `update.json`, `README.md`, and `tests/test_safety.sh`.

## [v1.2.1]
- Set module author to `yahyakhan0`.
- Added `update.json` and `updateJson` entry in `module.prop` for Magisk, KernelSU, and APatch update checks.
- Added `scripts/build.sh` and `.github/workflows/release.yml` to run tests, build flashable zips, generate SHA-256 checksums, and publish GitHub Releases on version tags.
- Added `README.md` and `CHANGELOG.md`.

## [v1.2.0]
- Replaced linear `apps.find()` scans with an `O(1)` `appsByPkg` index map.
- Switched `#pkgList` row listeners to delegated handlers and patched only changed rows on single selection.
- Debounced search input (90ms) and added `content-visibility: auto` to app and backup cards.
- Cached Kyant SDF displacement maps in `liquid.js` to remove dropdown/modal open stalls.

## [v1.1.9]
- Added synchronous `localStorage` cache hydration (`users`, version, app list + labels, backups, logs) for instant GUI load.
- Decoupled startup refresh so app listing no longer blocks on `dumpsys user`.
- Rendered packages before `ksu.getPackagesInfo()` resolves missing labels.
- Added inline `Updating` indicators and spinning refresh icon without clearing cached lists.

## [v1.1.8]
- Split inspection into fast metadata (`app_meta`, `batch_meta`) and background storage sizing (`app_sizes`, `batch_sizes`).
- Added optimistic batch row rendering with chunked progress indicators and per-app TTL caching.
- Deferred tab-switch inspection via `requestAnimationFrame` and disabled Sync/Backup while metadata is unverified.

## [v1.1.7]
- Added read-only ABX SSAID capture (`abx2xml` without `-i`).
- Captured AppOps UID mode separately from package mode.
- Added optional APK + split APK backup/restore, rich `.meta` files, and SHA-256 verification.

## [v1.1.6]
- Hardened tar extraction, path traversal checks, exclusions, `.keep` recovery, `lib` symlink preservation, and cache/targetSdk attributes.

## [v1.1.5]
- Fixed backup mode CLI parsing, `inspect.sh` source user arguments, cross-user restore XML rewriting and base selection, and stale `u0` filter text.

## [v1.1.4]
- Added OBB and Android/media backup/restore, full runtime permissions and AppOps capture, SSAID capture, standalone backup mode, and cross-user restore.

## [v1.1.3]
- Added dynamic source and target user selection with strict read-only source path guards.
