# User App Data Sync

Author: **yahyakhan0**

Root module for KernelSU, APatch, and Magisk that clones app data between any two Android users and manages standalone backups with a self-contained WebUI.

## What it does

- **Dynamic multi-user sync (`sync`, `batch`)**: Choose any unlocked Android user as source (e.g. `0`, `10`, `11`) and any other unlocked user as target.
- **Read-only source enforcement**: Source paths are validated against writes and deletions in `assert_safe_dst_path`. Source data is never modified; optional `am force-stop` on the source app is off by default.
- **Standalone backup and cross-user restore (`backup`, `restore`)**: Create restore points without touching target data, then restore to the original user or a different user with path rewriting.
- **System UID protection**: Packages with `appId < 10000` are blocked from syncing.
- **Instant WebUI**: Cached startup hydration, persistent cross-user app label cache with chunked `ksu.getPackagesInfo()` and in-place row patching, two-phase inspection (fast UID/SELinux/keystore check first, background `du -sh` sizing second), debounced search, scoped scroll CSS variables, and live job status polling.

## Data covered

Each sync or backup set handles:

| Part | Path | Notes |
| --- | --- | --- |
| CE data | `/data/user/<user>/<pkg>` | Keeps `app_webview` and `no_backup` (strips Chromium locks/GPU caches on target copy); excludes `.ota`, and `cache`/`code_cache` unless `Include app cache & code_cache` is enabled (sync only). Strips `shared_prefs/com.google.android.gms.appid.xml` unless `Keep FCM push token` is enabled |
| DE data | `/data/user_de/<user>/<pkg>` | Same exclusions as CE; internal `lib` symlinks on target are preserved |
| External data | `/data/media/<user>/Android/data/<pkg>` | Keeps `Backup_*` dirs; skips `.thumbnails`, `.ota`, and `cache`/`code_cache` unless cache toggle is enabled (sync only) |
| OBB | `/data/media/<user>/Android/obb/<pkg>` | Optional toggle; restored with probed sibling/cross-user `ext_obb_rw` attrs (fallback `restorecon`) |
| Media | `/data/media/<user>/Android/media/<pkg>` | Optional toggle; restored with probed sibling/cross-user `media_rw` attrs (fallback `restorecon`) |
| APK + splits | Base and split APKs from `pm path` | Optional on standalone backups; reinstalled on restore if missing |
| Metadata | `.perms`, `.meta`, `.set` | Runtime permissions (granted and revoked, including custom permissions), AppOps (UID and package modes), read-only ABX SSAID capture, app version, `targetSdk`, installer, split count, and SHA-256 checksums |

When copying or restoring across different user IDs, hardcoded user paths (unescaped, JSON-escaped `\/`, `file://`, `/mnt/user/<src>/emulated/<src>`, `/mnt/pass_through/<src>/emulated/<src>`, CE/DE/media/storage, and `/data/data/<pkg>` when `src=0`) are rewritten in text config files (`.xml`, `.json`, `.conf`, `.cfg`, `.ini`, `.prop`, `.properties`, `.txt`, `.prefs`) with binary-file skipping, safely updated in SQLite `TEXT` columns via `sqlite3 -batch -noheader -init /dev/null` with WAL checkpointing and flat per-form `UPDATE` statements (detecting extensionless Room DBs in `databases/` by their `SQLite format 3` header, using NUL-safe grep for Toybox, skipping virtual/FTS/RTree shadow tables, running per-table transactions with stderr logging — never raw `sed`), and repointed in internal symlinks (including `/data/media/<src>`). Binary datastore/protobuf files (such as `*.preferences_pb` and `*.pb`) are scanned NUL-safely and logged with a warning if source paths are found. Release zips bundle static `arm64-v8a` and `armeabi-v7a` `sqlite3` binaries under `bin/<abi>/sqlite3` (built from the official SQLite amalgamation with SHA3-256 verification and Bionic `PT_TLS` alignment `>= 64` on ARM64 / `>= 32` on ARM32), with fallback lookup to `PATH`, Termux, and root bins. Ownership (`chown`), installd cache GID (`+10000` / mode `2771`), modes, and SELinux contexts (including distinct per-file types remapped to the target MCS level) are re-applied for the target user (`user * 100000 + appId`).

## Safety model

- `assert_safe_dst_path` verifies every destructive or write target belongs strictly to the selected target user directory and rejects source paths, `/data/data` aliases, and traversal (`..`).
- `tar_ok` rejects absolute paths and `..` traversal before extraction.
- Pre-wipe backups (enabled by default for sync) save the target app's existing state before wiping, with `.keep` recovery on interrupted moves.
- `abx2xml` is only ever called read-only (never `-i`).
- Backups are verified against recorded SHA-256 hashes before restore when `sha256sum` is available.

## Installation and updates

1. Download the latest `user_app_sync-vX.Y.Z.zip` from [GitHub Releases](https://github.com/yahyakhan0/user_app_sync/releases).
2. Flash it in KernelSU, APatch, or Magisk. KernelSU native hot install is used when supported; otherwise `customize.sh` swaps in the live copy.
3. Future updates are fetched automatically via `updateJson` in `module/module.prop`, pointing to `update.json` on `main`.

## Usage

Open the module WebUI from your root manager:

1. **Sync**: Pick a **Source user** (read-only) and **Target user**. Both must be unlocked once after boot before syncing.
2. **Apps**: Tap one app to select it, or long-press / tap **Select** for batch selection. Use the filter chips (`User <src>`, `User <dst>`, `Not in <dst>`) and search box.
3. Toggle what to include (`Stop source app before reading`, `Backup target before wiping`, `Include APK & split APKs in backup`, `Include external Android/data`, `Include external Android/obb`, `Include external Android/media`, `Include app cache & code_cache` [sync only], `Rewrite source paths`, `Mirror permissions & AppOps`, `Keep FCM push token (gms.appid.xml)`).
4. Tap **Copy** to clone to the target user, or **Backup** to save a standalone read-only snapshot.
5. **Backups**: View saved backup sets (`BACKUP` / `PREWIPE`), restore to any unlocked user, or delete sets.
6. **Logs**: View run logs and export any log to `/sdcard/Download` as `.txt`.

### CLI usage

```sh
sh /data/adb/modules/user_app_sync/scripts/sync.sh sync <src> <dst> <pkg> [bakTarget ext fixXml perms volatile stopSrc obb media cache]
sh /data/adb/modules/user_app_sync/scripts/sync.sh batch <src> <dst> <bakTarget ext fixXml perms volatile stopSrc obb media [cache]> <pkg...>
sh /data/adb/modules/user_app_sync/scripts/sync.sh backup <src> <ext> <obb> <media> <volatile> <stopSrc> [incApk] <pkg...>
sh /data/adb/modules/user_app_sync/scripts/sync.sh restore <pkg> <dst> <timestamp> [set_file]
```

## Runtime paths

| Path | Purpose |
| --- | --- |
| `/data/adb/modules/user_app_sync` | Installed module and WebUI |
| `/data/adb/user_app_sync_backups` | Backup sets (`.set`, `.meta`, `.perms`, `.tar`/`.tar.gz`) |
| `/data/adb/user_app_sync_logs` | Run logs and `webui_debug.log` |
| `/data/adb/user_app_sync_work` | Lockfile, live job status, and temporary staging |

All runtime directories are created with mode `0700`; logs and metadata are written with mode `0600`.

## Building and testing

Run the automated safety and contract tests:

```sh
sh tests/test_safety.sh
```

Build a flashable zip locally (outputs `dist/user_app_sync-<version>.zip` and `.sha256`):

```sh
sh scripts/build.sh
```

Release builds in `.github/workflows/release.yml` also run `sh scripts/build_sqlite3.sh` (requires Android NDK) to compile static `arm64-v8a` and `armeabi-v7a` `sqlite3` binaries into `module/bin/<abi>/sqlite3` before packaging.

Pushing a tag matching `v*` (where the tag equals `version` in `module/module.prop`) triggers `.github/workflows/release.yml`, which runs tests, builds static Android `sqlite3` binaries, packages and verifies the zip, uploads artifacts, and publishes the GitHub Release.

## Repository layout

```text
module/
  customize.sh       Hot-install and live copy installer
  hotinstall.sh      Permissions, SELinux restorecon, lock check
  uninstall.sh       Removes work and tmp directories (keeps backups & logs)
  module.prop        Module metadata and updateJson URL
  scripts/
    inspect.sh       Read-only queries, two-phase inspection, status/log API
    sync.sh          Sync, batch, backup, and restore engine
  webroot/
    index.html       Self-contained WebUI and state/caching logic
    miuix.css        UI styles and layout optimizations
    liquid.js        Floating bottom bar, cached glass lens maps, scoped scroll header
scripts/
  build.sh           Flashable zip packager
  build_sqlite3.sh   Static Android sqlite3 builder (arm64-v8a & armeabi-v7a)
tests/
  test_safety.sh     Shell safety, helper, CLI contract, metadata, and JS syntax checks
update.json          Root manager update manifest
CHANGELOG.md         Release notes
```

## Limitations

- Apps storing session keys in Android Keystore or hardware-backed encryption will usually require signing in again on the target user.
- Both source and target users must be unlocked (`RUNNING_UNLOCKED`) before syncing or restoring encrypted CE storage.
- `uninstall.sh` removes temporary work directories only; saved backups in `/data/adb/user_app_sync_backups` and logs in `/data/adb/user_app_sync_logs` are preserved until deleted manually.
