# Changelog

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
