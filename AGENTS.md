# AGENTS.md — user_app_sync

## Scope and Goal
- Self-contained KernelSU/Magisk root module with a non-blocking Miuix WebUI for same-device cross-user Android app sharing/cloning (`sync` and `batch`).
- Do not spend effort on standalone backups unless explicitly asked. Stay focused on bit-complete app data cloning, hardcoded path rewriting, permissions/SELinux fidelity, bundled self-contained tools, and a zero-lag WebUI.

## Hard Constraints
- Keep `$SRC` and `$DST` completely dynamic. Never hardcode user `0`, user `10`, `/data/data`, or `/sdcard`.
- `$SRC` is strictly read-only for writes: never write, `chown`, `chmod`, `chcon`, checkpoint, clean up, or delete inside `$SRC`.
- Full read-only inspection of `$SRC` (`stat`, `ls -Z`, `readlink`, `find`, `cp -a`) is allowed and should be used to mirror modes and SELinux types accurately onto `$DST`.
- Validate target paths with `assert_safe_dst_path` before any write or wipe.

## Target Runtime and Shell Rules
- Target device runtime: Android `mksh` + `Toybox` + `KernelSU` (`u:r:ksu:s0`), ARM64 Bionic (reference device: Motorola `genevn`, Stock Android 14 SDK 34, GKI `5.10.240`).
- Write strict POSIX/`mksh`-compatible shell—no `bash`-only syntax (`[[`, arrays, `shopt`).
- On Android `mksh`, `printf` executes `/system/bin/printf` and fails with `E2BIG` ("Argument list too long") if any argument approaches Linux's 128 KB `MAX_ARG_STRLEN`. Keep SQL/command strings compact and linear; never nest exponential string builders.
- Toybox `grep` stops matching at NUL (`\0`) bytes on binary input. Strip NUL bytes (`tr '\000' '\n'`) before grepping SQLite DBs, WALs, or protobuf files.
- Detect SQLite DBs by `"SQLite format 3"` header (not only `.db`/`.sqlite` extensions—Android Room DBs in `databases/` often have no extension). Never run raw `sed` on binaries or SQLite files.
- Pass explicit `-batch -noheader` (or `.mode list` / `.headers off`) when parsing `sqlite3` output so TTY box formatting or `.sqliterc` cannot break queries.
- Bundled binaries under `module/bin/arm64-v8a/` must be built for Android NDK/Bionic (`PT_TLS` `p_align >= 64` on ARM64).

## WebUI Rules
- Keep UI operations non-blocking: use `ksu.spawn()`, chunked frame yields, persistent label/metadata caching, and live status indicators. Avoid full `#pkgList` DOM rebuilds during scrolling or label resolution, and keep scroll CSS vars scoped off `document.documentElement`.

## Workflow and Verification
- Work step by step: check git history first, implement one logical fix at a time, run `tests/test_safety.sh` and `scripts/build.sh`, keep `module/module.prop`, `update.json`, `CHANGELOG.md`, `README.md`, and headers aligned, then commit and push cleanly.
