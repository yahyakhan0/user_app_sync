# Changelog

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
