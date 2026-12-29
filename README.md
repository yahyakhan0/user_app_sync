# User App Data Sync

Author: **yahyakhan0**

Root module for KernelSU, APatch, and Magisk that clones app data between any two Android users and manages standalone backups with a self-contained WebUI.

## What it does

- **Dynamic multi-user sync (`sync`, `batch`)**: Choose any unlocked Android user as source (e.g. `0`, `10`, `11`) and any other unlocked user as target.
- **Read-only source enforcement**: Source paths are validated against writes and deletions in `assert_safe_dst_path`. Source data is never modified; optional `am force-stop` on the source app is off by default.
- **Standalone backup and cross-user restore (`backup`, `restore`)**: Create restore points without touching target data, then restore to the original user or a different user with path rewriting.
- **System UID protection**: Packages with `appId < 10000` are blocked from syncing.
- **Instant WebUI**: Cached startup hydration, two-phase inspection (fast UID/SELinux/keystore check first, background `du -sh` sizing second), debounced search, and live job status polling.

## Data covered

Each sync or backup set handles:

| Part | Path | Notes |
| --- | --- | --- |
| CE data | `/data/user/<user>/<pkg>` | Excludes `cache`, `code_cache`, `.ota`, `no_backup`, and `app_webview` unless volatile data is enabled |
| DE data | `/data/user_de/<user>/<pkg>` | Same exclusions as CE; internal `lib` symlinks on target are preserved |
| External data | `/data/media/<user>/Android/data/<pkg>` | Skips caches and `Backup_*` / `.thumbnails` temp dirs |
| OBB | `/data/media/<user>/Android/obb/<pkg>` | Optional toggle; restored with `ext_obb_rw` attrs |
| Media | `/data/media/<user>/Android/media/<pkg>` | Optional toggle; restored with `media_rw` attrs |
| APK + splits | Base and split APKs from `pm path` | Optional on standalone backups; reinstalled on restore if missing |
| Metadata | `.perms`, `.meta`, `.set` | Runtime permissions (granted and revoked), AppOps (UID and package modes), read-only ABX SSAID capture, app version, and SHA-256 checksums |

When copying or restoring across different user IDs, hardcoded user paths inside `shared_prefs` XML files (such as `/data/user/<src>/...`, `/data/user_de/<src>/...`, and `/storage/emulated/<src>/...`) and internal symlinks are rewritten to the target user ID. Ownership (`chown`), modes, and SELinux contexts are re-applied for the target user (`user * 100000 + appId`).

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
3. Toggle what to include (`APK & splits`, `Android/data`, `Android/obb`, `Android/media`, `Rewrite XML`, `Permissions & AppOps`, `app_webview & no_backup`, `Stop source app`, `Backup target before wiping`).
4. Tap **Copy** to clone to the target user, or **Backup** to save a standalone read-only snapshot.
5. **Backups**: View saved backup sets (`BACKUP` / `PREWIPE`), restore to any unlocked user, or delete sets.
6. **Logs**: View run logs and export any log to `/sdcard/Download` as `.txt`.

### CLI usage

```sh
sh /data/adb/modules/user_app_sync/scripts/sync.sh sync <src> <dst> <pkg> [bakTarget ext fixXml perms volatile stopSrc obb media]
sh /data/adb/modules/user_app_sync/scripts/sync.sh batch <src> <dst> <bakTarget ext fixXml perms volatile stopSrc obb media> <pkg...>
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

Pushing a tag matching `v*` (where the tag equals `version` in `module/module.prop`) triggers `.github/workflows/release.yml`, which runs tests, builds the zip, uploads artifacts, and publishes the GitHub Release.

## Repository layout

```text
module/
  customize.sh       Hot-install and live copy installer
  hotinstall.sh      Permissions, SELinux restorecon, lock check
  uninstall.sh       Removes work and tmp directories (keeps backups)
  module.prop        Module metadata and updateJson URL
  scripts/
    inspect.sh       Read-only queries, two-phase inspection, status/log API
    sync.sh          Sync, batch, backup, and restore engine
  webroot/
    index.html       Self-contained WebUI and state/caching logic
    miuix.css        UI styles and layout optimizations
    liquid.js        Floating bottom bar and cached glass lens maps
scripts/
  build.sh           Flashable zip packager
tests/
  test_safety.sh     Shell safety, helper, CLI contract, and JS syntax checks
update.json          Root manager update manifest
CHANGELOG.md         Release notes
```

## Limitations

- Apps storing session keys in Android Keystore or hardware-backed encryption will usually require signing in again on the target user.
- Both source and target users must be unlocked (`RUNNING_UNLOCKED`) before syncing or restoring encrypted CE storage.
- `uninstall.sh` removes temporary work directories only; saved backups in `/data/adb/user_app_sync_backups` are preserved until deleted manually.
