#!/usr/bin/env sh
# Automated safety & correctness tests for user_app_sync scripts.
set -eu

REPO_ROOT=$(cd "${0%/*}/.." && pwd)
SYNC_SH="$REPO_ROOT/module/scripts/sync.sh"
INSPECT_SH="$REPO_ROOT/module/scripts/inspect.sh"

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s\n' "$1" >&2; }

echo "=== 1. Shell syntax checks ==="
for f in "$REPO_ROOT"/module/*.sh "$REPO_ROOT"/module/scripts/*.sh; do
  if sh -n "$f"; then ok "sh -n ${f#$REPO_ROOT/}"; else bad "sh -n ${f#$REPO_ROOT/}"; fi
done

echo "=== 2. Extract and test sync.sh helpers ==="
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# Extract only helper function definitions from sync.sh (skip top-level setup code).
awk '
  /^(valid_uid|valid_pkg|assert_safe_dst_path|with_entries|copy_into|copy_tree|tar_ok|restore_tree|rewrite_xml|fix_links|ctx_of|own_tree|apply_media_attrs|file_sha256|verify_part_sha256|save_user_perms)\(\)/ { cap=1 }
  cap { print }
  cap && /^\}/ { cap=0 }
' "$SYNC_SH" > "$TMP_DIR/helpers.sh"

cat > "$TMP_DIR/driver.sh" <<EOF
#!/usr/bin/env sh
set -u
LOG_BUF=""
log() { LOG_BUF="\$LOG_BUF \$1"; }
log_file_only() { :; }
fail() { echo "FAIL:\$1"; exit 42; }
SE_MODE="Disabled"
TARGET_UID_NUM=1110123
CALC_CTX="u:object_r:app_data_file:s0:c1,c2,c3,c4"
ctx_of() { echo "\$CALC_CTX"; }
. "$TMP_DIR/helpers.sh"

# Test valid_uid
for u in 0 1 10 11 999; do
  valid_uid "\$u" || { echo "valid_uid failed for \$u"; exit 1; }
done
for u in "" 00 01 010 -1 abc "10 11"; do
  if valid_uid "\$u"; then echo "valid_uid accepted bad \$u"; exit 1; fi
done

# Test assert_safe_dst_path across dynamic pairs including OBB and media
PKG="com.example.app"
MODE="sync"

# Valid: 0 -> 11
SRC=0; DST=11
(assert_safe_dst_path "/data/user/11/\$PKG") || exit 1
(assert_safe_dst_path "/data/user_de/11/\$PKG/files") || exit 1
(assert_safe_dst_path "/data/media/11/Android/data/\$PKG") || exit 1
(assert_safe_dst_path "/data/media/11/Android/obb/\$PKG") || exit 1
(assert_safe_dst_path "/data/media/11/Android/media/\$PKG") || exit 1

# Valid: 10 -> 11
SRC=10; DST=11
(assert_safe_dst_path "/data/user/11/\$PKG") || exit 1

# Valid: 11 -> 0 (source 11 read-only, target 0)
SRC=11; DST=0
(assert_safe_dst_path "/data/user/0/\$PKG") || exit 1

# Must reject: writing to SRC (0, 10, 11)
SRC=0; DST=11
(assert_safe_dst_path "/data/user/0/\$PKG") >/dev/null 2>&1 && exit 2
(assert_safe_dst_path "/data/user_de/0/\$PKG") >/dev/null 2>&1 && exit 2
(assert_safe_dst_path "/data/media/0/Android/data/\$PKG") >/dev/null 2>&1 && exit 2
(assert_safe_dst_path "/data/media/0/Android/obb/\$PKG") >/dev/null 2>&1 && exit 2
(assert_safe_dst_path "/data/media/0/Android/media/\$PKG") >/dev/null 2>&1 && exit 2
(assert_safe_dst_path "/data/data/\$PKG") >/dev/null 2>&1 && exit 2

SRC=10; DST=11
(assert_safe_dst_path "/data/user/10/\$PKG") >/dev/null 2>&1 && exit 3
(assert_safe_dst_path "/data/user_de/10/\$PKG") >/dev/null 2>&1 && exit 3
(assert_safe_dst_path "/data/media/10/Android/data/\$PKG") >/dev/null 2>&1 && exit 3
(assert_safe_dst_path "/data/user/10/\$PKG/../11/\$PKG") >/dev/null 2>&1 && exit 3

# Must reject: SRC == DST
SRC=11; DST=11
(assert_safe_dst_path "/data/user/11/\$PKG") >/dev/null 2>&1 && exit 4

# Must reject: wrong target user
SRC=10; DST=11
(assert_safe_dst_path "/data/user/12/\$PKG") >/dev/null 2>&1 && exit 5

# Must reject: /data/data alias even when DST=0
SRC=10; DST=0
(assert_safe_dst_path "/data/data/\$PKG") >/dev/null 2>&1 && exit 6

echo "HELPERS_OK"
EOF

if OUT=$(sh "$TMP_DIR/driver.sh" 2>&1) && echo "$OUT" | grep -q "HELPERS_OK"; then
  ok "valid_uid & assert_safe_dst_path (CE/DE/data/OBB/media, 0->11, 10->11, 11->0, RO guards)"
else
  bad "helper test failed: $OUT"
fi

echo "=== 3. Test XML rewrite, fix_links, and exclusions ==="
mkdir -p "$TMP_DIR/xmltest/shared_prefs"
cat > "$TMP_DIR/xmltest/shared_prefs/prefs.xml" <<'XEOF'
<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
  <string name="db">/data/user/10/com.example.app/databases/main.db</string>
  <string name="de">/data/user_de/10/com.example.app/files/key</string>
  <string name="ext">/storage/emulated/10/Android/data/com.example.app/files</string>
  <string name="other">/storage/emulated/10</string>
</map>
XEOF

sh -c "
  PKG='com.example.app'; SRC=10; DST=11; PATCHED=0; SE_MODE='Disabled'; TARGET_UID_NUM=1110123
  . '$TMP_DIR/helpers.sh'
  log() { :; }; log_file_only() { :; }; assert_safe_dst_path() { :; }; ctx_of() { echo 'x'; }
  chown() { :; }; chmod() { :; }; chcon() { :; }
  rewrite_xml '$TMP_DIR/xmltest'
  [ \"\$PATCHED\" -eq 1 ] || exit 1
"
if grep -q '/data/user/11/com.example.app/databases/main.db' "$TMP_DIR/xmltest/shared_prefs/prefs.xml" \
  && grep -q '/data/user_de/11/com.example.app/files/key' "$TMP_DIR/xmltest/shared_prefs/prefs.xml" \
  && grep -q '/storage/emulated/11/Android/data/com.example.app/files' "$TMP_DIR/xmltest/shared_prefs/prefs.xml" \
  && grep -q '>/storage/emulated/11<' "$TMP_DIR/xmltest/shared_prefs/prefs.xml" \
  && ! grep -q '/10' "$TMP_DIR/xmltest/shared_prefs/prefs.xml"; then
  ok "rewrite_xml dynamically rewrites User 10 -> User 11"
else
  bad "rewrite_xml failed for User 10 -> User 11"
  cat "$TMP_DIR/xmltest/shared_prefs/prefs.xml"
fi

mkdir -p "$TMP_DIR/linktest"
ln -s "/data/user/10/com.example.app/files/a" "$TMP_DIR/linktest/l1"
ln -s "/storage/emulated/10/Downloads/b" "$TMP_DIR/linktest/l2"
ln -s "/data/media/10/Android/obb/com.example.app/main.obb" "$TMP_DIR/linktest/l3"
ln -s "/data/media/10/Android/media/com.example.app/WhatsApp" "$TMP_DIR/linktest/l4"
ln -s "/etc/passwd" "$TMP_DIR/linktest/badlink"
sh -c "
  PKG='com.example.app'; SRC=10; DST=12
  DST_CE='/data/user/12/com.example.app'
  DST_DE='/data/user_de/12/com.example.app'
  DST_EXT='/data/media/12/Android/data/com.example.app'
  DST_OBB='/data/media/12/Android/obb/com.example.app'
  DST_MEDIA='/data/media/12/Android/media/com.example.app'
  . '$TMP_DIR/helpers.sh'
  log() { :; }; assert_safe_dst_path() { :; }
  fix_links '$TMP_DIR/linktest'
"
if [ "$(readlink "$TMP_DIR/linktest/l1")" = "/data/user/12/com.example.app/files/a" ] \
  && [ "$(readlink "$TMP_DIR/linktest/l2")" = "/storage/emulated/12/Downloads/b" ] \
  && [ "$(readlink "$TMP_DIR/linktest/l3")" = "/data/media/12/Android/obb/com.example.app/main.obb" ] \
  && [ "$(readlink "$TMP_DIR/linktest/l4")" = "/data/media/12/Android/media/com.example.app/WhatsApp" ] \
  && [ ! -L "$TMP_DIR/linktest/badlink" ]; then
  ok "fix_links repoints User 10 -> User 12 (CE/OBB/media) and removes escaping symlinks"
else
  bad "fix_links failed"
fi

mkdir -p "$TMP_DIR/exttest/files" "$TMP_DIR/exttest/cache" "$TMP_DIR/exttest/code_cache" "$TMP_DIR/exttest/.ota" "$TMP_DIR/exttest/no_backup" "$TMP_DIR/exttest/app_webview"
ENTRIES=$(sh -c "
  INC_VOLATILE=0; INC_CACHE=0
  . '$TMP_DIR/helpers.sh'
  with_entries '$TMP_DIR/exttest' printf '%s\n'
" | sort | tr '\n' ' ')
if [ "$ENTRIES" = "./app_webview ./files ./no_backup " ]; then
  ok "with_entries keeps app_webview/no_backup and excludes cache/code_cache/.ota when INC_CACHE=0"
else
  bad "with_entries unexpected output: '$ENTRIES'"
fi

ENTRIES_CACHE=$(sh -c "
  INC_VOLATILE=0; INC_CACHE=1
  . '$TMP_DIR/helpers.sh'
  with_entries '$TMP_DIR/exttest' printf '%s\n'
" | sort | tr '\n' ' ')
if [ "$ENTRIES_CACHE" = "./app_webview ./cache ./code_cache ./files ./no_backup " ]; then
  ok "with_entries includes cache and code_cache when INC_CACHE=1"
else
  bad "with_entries INC_CACHE=1 unexpected output: '$ENTRIES_CACHE'"
fi

mkdir -p "$TMP_DIR/data/media/10/Android/media/com.example.app/WhatsApp" \
  "$TMP_DIR/data/media/10/Android/media/com.example.app/.thumbnails" \
  "$TMP_DIR/data/media/10/Android/media/com.example.app/Backup_tmp" \
  "$TMP_DIR/data/media/10/Android/media/com.example.app/cache"
MED_ENTRIES=$(sh -c "
  INC_VOLATILE=0; INC_CACHE=0
  sed 's|/data/media/\*|$TMP_DIR/data/media/*|g' '$TMP_DIR/helpers.sh' > '$TMP_DIR/helpers_med.sh'
  . '$TMP_DIR/helpers_med.sh'
  with_entries '$TMP_DIR/data/media/10/Android/media/com.example.app' printf '%s\n'
" | sort | tr '\n' ' ')
if [ "$MED_ENTRIES" = "./Backup_tmp ./WhatsApp " ]; then
  ok "with_entries keeps Backup_* and excludes .thumbnails/cache on /data/media/*"
else
  bad "with_entries media unexpected output: '$MED_ENTRIES'"
fi

mkdir -p "$TMP_DIR/cpsrc/shared_prefs" "$TMP_DIR/cpsrc/app_webview/Default/GPUCache" "$TMP_DIR/cpsrc/app_webview/ShaderCache" "$TMP_DIR/cpsrc/app_webview/GrShaderCache" "$TMP_DIR/cpsrc/no_backup" "$TMP_DIR/cpdst"
echo "token" > "$TMP_DIR/cpsrc/shared_prefs/com.google.android.gms.appid.xml"
echo "keep" > "$TMP_DIR/cpsrc/shared_prefs/main.xml"
echo "cookies" > "$TMP_DIR/cpsrc/app_webview/Default/Cookies"
echo "nb" > "$TMP_DIR/cpsrc/no_backup/workdb"
ln -s "host-123" "$TMP_DIR/cpsrc/app_webview/SingletonLock"
echo "ck" > "$TMP_DIR/cpsrc/app_webview/SingletonCookie"
echo "sk" > "$TMP_DIR/cpsrc/app_webview/SingletonSocket"
echo "gpu" > "$TMP_DIR/cpsrc/app_webview/Default/GPUCache/data_0"
if sh -c "
  INC_VOLATILE=0; INC_CACHE=0
  . '$TMP_DIR/helpers.sh'
  log() { :; }; assert_safe_dst_path() { :; }
  copy_tree '$TMP_DIR/cpsrc' '$TMP_DIR/cpdst'
" && [ -f "$TMP_DIR/cpsrc/shared_prefs/com.google.android.gms.appid.xml" ] \
  && [ -L "$TMP_DIR/cpsrc/app_webview/SingletonLock" ] \
  && [ -d "$TMP_DIR/cpsrc/app_webview/Default/GPUCache" ] \
  && [ ! -f "$TMP_DIR/cpdst/shared_prefs/com.google.android.gms.appid.xml" ] \
  && [ -f "$TMP_DIR/cpdst/shared_prefs/main.xml" ] \
  && [ -f "$TMP_DIR/cpdst/no_backup/workdb" ] \
  && [ -f "$TMP_DIR/cpdst/app_webview/Default/Cookies" ] \
  && [ ! -L "$TMP_DIR/cpdst/app_webview/SingletonLock" ] \
  && [ ! -e "$TMP_DIR/cpdst/app_webview/SingletonCookie" ] \
  && [ ! -e "$TMP_DIR/cpdst/app_webview/SingletonSocket" ] \
  && [ ! -e "$TMP_DIR/cpdst/app_webview/Default/GPUCache" ] \
  && [ ! -e "$TMP_DIR/cpdst/app_webview/ShaderCache" ] \
  && [ ! -e "$TMP_DIR/cpdst/app_webview/GrShaderCache" ]; then
  ok "copy_tree keeps source read-only, preserves no_backup/app_webview cookies, and strips Chromium locks/GPU caches & gms.appid.xml on target"
else
  bad "copy_tree fidelity / stripping check failed"
fi

# tar_ok rejects traversal & absolute paths; restore_tree preserves 0664 under umask 077 & preserves lib symlink
python3 - "$TMP_DIR" <<'PYEOF'
import io, os, sys, tarfile
d = sys.argv[1]
def make_tar(path, members):
    with tarfile.open(path, "w") as tf:
        for name, data, mode in members:
            ti = tarfile.TarInfo(name)
            ti.size = len(data)
            ti.mode = mode
            tf.addfile(ti, io.BytesIO(data))
make_tar(os.path.join(d, "good.tar"), [("./files/a.txt", b"ok", 0o664), ("./lib", b"stale", 0o644)])
make_tar(os.path.join(d, "bad_abs.tar"), [("/etc/passwd", b"x", 0o644)])
make_tar(os.path.join(d, "bad_dot.tar"), [("./files/../../evil", b"x", 0o644)])
PYEOF
mkdir -p "$TMP_DIR/rest"
ln -s "/data/app/new/lib/arm64" "$TMP_DIR/rest/lib"
if sh -c "
  umask 077
  . '$TMP_DIR/helpers.sh'
  log() { :; }; assert_safe_dst_path() { :; }
  tar_ok '$TMP_DIR/good.tar' || exit 1
  tar_ok '$TMP_DIR/bad_abs.tar' && exit 2
  tar_ok '$TMP_DIR/bad_dot.tar' && exit 3
  restore_tree '$TMP_DIR/good.tar' '$TMP_DIR/rest' || exit 4
  [ \"\$(readlink '$TMP_DIR/rest/lib')\" = '/data/app/new/lib/arm64' ] || exit 5
  MODE=\$(stat -c '%a' '$TMP_DIR/rest/files/a.txt')
  [ \"\$MODE\" = '664' ] || { echo \"bad mode \$MODE\"; exit 6; }
"; then
  ok "tar_ok rejects traversal/abs paths; restore_tree preserves 0664 and lib symlink under umask 077"
else
  bad "tar_ok / restore_tree check failed"
fi

echo "=== 4. Test WebUI inline JS syntax ==="
python3 - <<PYEOF "$REPO_ROOT/module/webroot/index.html" "$TMP_DIR/webui.js"
import re, sys
html = open(sys.argv[1], encoding="utf-8").read()
scripts = re.findall(r"<script(?:\s+[^>]*)?>(.*?)</script>", html, flags=re.S|re.I)
# Combine inline scripts (skip empty src tags)
code = "\n;\n".join(s for s in scripts if s.strip())
open(sys.argv[2], "w", encoding="utf-8").write(code)
PYEOF
if node --check "$TMP_DIR/webui.js"; then
  ok "node --check module/webroot/index.html inline JS"
else
  bad "node --check module/webroot/index.html inline JS"
fi
if node --check "$REPO_ROOT/module/webroot/liquid.js"; then
  ok "node --check module/webroot/liquid.js"
else
  bad "node --check module/webroot/liquid.js"
fi

echo "=== 5. Test CLI arg parsing and WebUI call contracts ==="
if python3 - "$SYNC_SH" "$INSPECT_SH" "$REPO_ROOT/module/webroot/index.html" <<'PYEOF'
import re, subprocess, sys

sync_sh = open(sys.argv[1], encoding="utf-8").read()
inspect_sh = open(sys.argv[2], encoding="utf-8").read()
html = open(sys.argv[3], encoding="utf-8").read()

# Extract just the mode/argument parsing block (up to top-level esac)
m = re.search(r'(MODE=sync.*?^esac)', sync_sh, flags=re.S | re.M)
assert m, "Could not find mode parser block in sync.sh"
parser = m.group(1)

def run_parse(args):
    script = parser + '\nprintf "MODE=%s SRC=%s DST=%s PKG=%s BT=%s EXT=%s XML=%s PERM=%s VOL=%s STOP=%s OBB=%s MED=%s CACHE=%s APK=%s TS=%s BASE=%s ARGS=%s\\n" "$MODE" "$SRC" "$DST" "$PKG" "$BACKUP_TARGET" "$INC_EXT" "$FIX_XML" "$COPY_PERMS" "$INC_VOLATILE" "$STOP_SRC" "$INC_OBB" "$INC_MEDIA" "$INC_CACHE" "$INC_APK" "$RESTORE_TS" "$BACKUP_BASE" "$*"'
    out = subprocess.check_output(["sh", "-c", script, "sync.sh"] + args, text=True).strip()
    return out

assert run_parse(["sync", "0", "11", "com.a.b", "1", "0", "1", "1", "0", "1", "0", "1"]) == \
    "MODE=sync SRC=0 DST=11 PKG=com.a.b BT=1 EXT=0 XML=1 PERM=1 VOL=0 STOP=1 OBB=0 MED=1 CACHE=0 APK=0 TS= BASE= ARGS=0 11 com.a.b 1 0 1 1 0 1 0 1", "sync parse mismatch"
assert run_parse(["sync", "0", "11", "com.a.b", "1", "0", "1", "1", "0", "1", "0", "1", "1"]) == \
    "MODE=sync SRC=0 DST=11 PKG=com.a.b BT=1 EXT=0 XML=1 PERM=1 VOL=0 STOP=1 OBB=0 MED=1 CACHE=1 APK=0 TS= BASE= ARGS=0 11 com.a.b 1 0 1 1 0 1 0 1 1", "sync INC_CACHE parse mismatch"
assert run_parse(["batch", "10", "11", "1", "1", "1", "0", "0", "1", "0", "1", "com.a.b", "com.c.d"]) == \
    "MODE=batch SRC=10 DST=11 PKG= BT=1 EXT=1 XML=1 PERM=0 VOL=0 STOP=1 OBB=0 MED=1 CACHE=0 APK=0 TS= BASE= ARGS=com.a.b com.c.d", "batch parse mismatch"
assert run_parse(["batch", "10", "11", "1", "1", "1", "0", "0", "1", "0", "1", "1", "com.a.b", "com.c.d"]) == \
    "MODE=batch SRC=10 DST=11 PKG= BT=1 EXT=1 XML=1 PERM=0 VOL=0 STOP=1 OBB=0 MED=1 CACHE=1 APK=0 TS= BASE= ARGS=com.a.b com.c.d", "batch INC_CACHE parse mismatch"
assert run_parse(["backup", "11", "1", "0", "1", "0", "1", "com.a.b", "com.c.d"]) == \
    "MODE=backup SRC=11 DST= PKG= BT=0 EXT=1 XML=0 PERM=0 VOL=0 STOP=1 OBB=0 MED=1 CACHE=0 APK=0 TS= BASE= ARGS=com.a.b com.c.d", "backup parse mismatch"
assert run_parse(["backup", "11", "1", "0", "1", "0", "1", "1", "com.a.b", "com.c.d"]) == \
    "MODE=backup SRC=11 DST= PKG= BT=0 EXT=1 XML=0 PERM=0 VOL=0 STOP=1 OBB=0 MED=1 CACHE=0 APK=1 TS= BASE= ARGS=com.a.b com.c.d", "backup INC_APK parse mismatch"
assert 'abx2xml -i' not in sync_sh, "abx2xml must never use -i (read-only)"
assert "REAL_UID=$(stat -c '%u' \"$DST_CE\"" in sync_sh, "apply_data missing real installd UID probe"
assert "REAL_CTX=$(ls -Zd \"$DST_CE\"" in sync_sh, "apply_data missing real installd SELinux context probe"
assert run_parse(["restore", "com.a.b", "11", "20261229_120000", "com.a.b_u10_backup_20261229_120000.set"]) == \
    "MODE=restore SRC= DST=11 PKG=com.a.b BT=0 EXT=1 XML=1 PERM=0 VOL=1 STOP=0 OBB=1 MED=1 CACHE=0 APK=0 TS=20261229_120000 BASE=com.a.b_u10_backup_20261229_120000.set ARGS=com.a.b 11 20261229_120000 com.a.b_u10_backup_20261229_120000.set", "restore parse mismatch"

# inspect.sh must expose fast two-phase subcommands and retain legacy ones
for sub in ("app_info)", "batch_info)", "app_meta)", "app_sizes)", "batch_meta)", "batch_sizes)"):
    assert sub in inspect_sh, f"inspect.sh missing {sub}"

# WebUI inspect.sh callers must pass srcUser and use two-phase inspection
assert "app_meta ${sq(pkg)} ${sq(askedSrc)} ${sq(askedDst)}" in html, "app_meta missing srcUser"
assert "app_sizes ${sq(pkg)} ${sq(askedSrc)} ${sq(askedDst)}" in html, "app_sizes missing srcUser"
assert "batch_meta ${sq(askedSrc)} ${sq(askedDst)} ${args}" in html, "batch_meta missing srcUser"
assert "batch_sizes ${sq(askedSrc)} ${sq(askedDst)} ${args}" in html, "batch_sizes missing srcUser"
assert "hydrateCachedUI()" in html, "hydrateCachedUI missing"
for ind in ("appsRefreshInd", "backupsRefreshInd", "logsRefreshInd"):
    assert ind in html, f"missing refresh indicator {ind}"
assert "appsByPkg" in html and "apps.find(" not in html, "expected O(1) appsByPkg lookups"
assert "initPkgListEvents()" in html, "missing delegated #pkgList handlers"
assert "debouncedRenderApps()" in html, "missing debounced search"
assert "startRestore(pkg, dst, ts, base)" in html, "startRestore missing base arg"
assert 'appFilter === "u0"' not in html, "stale u0 filter check remains"
print("CONTRACTS_OK")
PYEOF
then
  ok "sync.sh CLI arg parsing (sync/batch+INC_CACHE/backup+INC_APK/restore), installd probe & WebUI contracts"
else
  bad "CLI arg parsing / WebUI contract test failed"
fi

echo "=== 6. Test SHA-256 verification and AppOps UID vs package mode ==="
if sh -c "
  . '$TMP_DIR/helpers.sh'
  echo 'hello' > '$TMP_DIR/b_ce.tar'
  SUM=\$(file_sha256 '$TMP_DIR/b_ce.tar')
  echo \"sha256_ce=\$SUM\" > '$TMP_DIR/b.meta'
  verify_part_sha256 '$TMP_DIR/b' ce '$TMP_DIR/b_ce.tar' || exit 1
  echo 'corrupted' > '$TMP_DIR/b_ce.tar'
  verify_part_sha256 '$TMP_DIR/b' ce '$TMP_DIR/b_ce.tar' && exit 2
  # Test save_user_perms distinguishes APPOP_UID vs APPOP and matches perms without .permission.
  read_ssaid_for_user() { echo 'deadbeef01234567'; }
  appops() {
    printf 'Uid mode: COARSE_LOCATION: foreground\nMANAGE_EXTERNAL_STORAGE: allow; time=+1m\n'
  }
  DUMP=\$(printf '  User 11:\n    runtime permissions:\n      android.permission.CAMERA: granted=true\n      android.permission.READ_CONTACTS: granted=false\n      com.custom.STATUS_ACCESS: granted=true, flags=[ USER_SET ]\n      org.example.CUSTOM_DENY: granted=false\n')
  save_user_perms 11 \"\$DUMP\" '$TMP_DIR/u11.perms'
  grep -qx 'PERM|android.permission.CAMERA' '$TMP_DIR/u11.perms' || exit 3
  grep -qx 'PERM_DENY|android.permission.READ_CONTACTS' '$TMP_DIR/u11.perms' || exit 4
  grep -qx 'PERM|com.custom.STATUS_ACCESS' '$TMP_DIR/u11.perms' || exit 8
  grep -qx 'PERM_DENY|org.example.CUSTOM_DENY' '$TMP_DIR/u11.perms' || exit 9
  grep -qx 'APPOP_UID|COARSE_LOCATION|foreground' '$TMP_DIR/u11.perms' || exit 5
  grep -qx 'APPOP|MANAGE_EXTERNAL_STORAGE|allow' '$TMP_DIR/u11.perms' || exit 6
  grep -qx 'SSAID|deadbeef01234567' '$TMP_DIR/u11.perms' || exit 7
"; then
  ok "verify_part_sha256 catches corruption; save_user_perms captures all runtime perms (incl. custom), APPOP_UID, APPOP, and SSAID"
else
  bad "SHA-256 / save_user_perms check failed"
fi

echo "=== 7. Test ctx_of, own_tree cache enforcement, and apply_media_attrs ==="
mkdir -p "$TMP_DIR/own/cache" "$TMP_DIR/own/code_cache" "$TMP_DIR/own/files"
echo "cached" > "$TMP_DIR/own/cache/item"
echo "code" > "$TMP_DIR/own/code_cache/item"
mkdir -p "$TMP_DIR/med/Android/data/com.other.app" "$TMP_DIR/med/Android/data/com.example.app/files"
mkdir -p "$TMP_DIR/med_empty/Android/data/com.example.app/files"
if sh -c "
  . '$TMP_DIR/helpers.sh'
  log() { :; }; run_logged() { echo \"RUN_LOGGED:\$*\" >> '$TMP_DIR/media.calls'; }
  assert_safe_dst_path() { :; }
  CALC_CTX='u:object_r:app_data_file:s0:c1,c2,c512,c768'
  SE_MODE='Enforcing'
  API_LEVEL=34
  TARGET_SDK=34
  TARGET_UID_NUM=1110123
  # Test ctx_of with MCS, without MCS, and unlabeled fallback
  ls() {
    case \"\$*\" in
      *case_s0*) echo 'u:object_r:app_data_file:s0 /x' ;;
      *case_mcs*) echo 'u:object_r:privapp_data_file:s0:c5,c256,c522,c768 /x' ;;
      *case_unlabeled*) echo 'u:object_r:unlabeled:s0 /x' ;;
      *com.other.app*) echo 'u:object_r:media_rw_data_file:s0:c522,c768 /sib' ;;
      *med/Android/data*) echo 'u:object_r:storage_file:s0 /p' ;;
      *med_empty/Android/data*) echo 'u:object_r:storage_file:s0 /p' ;;
      *) echo 'u:object_r:app_data_file:s0 /d' ;;
    esac
  }
  [ \"\$(ctx_of case_s0)\" = 'u:object_r:app_data_file:s0' ] || exit 1
  [ \"\$(ctx_of case_mcs)\" = 'u:object_r:privapp_data_file:s0:c5,c256,c522,c768' ] || exit 2
  [ \"\$(ctx_of case_unlabeled)\" = \"\$CALC_CTX\" ] || exit 3

  # Test own_tree always enforces cache GID (+10000), mode 2771, and SELinux on pre-existing cache/code_cache
  : > '$TMP_DIR/own.calls'
  chown() { echo \"chown \$*\" >> '$TMP_DIR/own.calls'; }
  chmod() { echo \"chmod \$*\" >> '$TMP_DIR/own.calls'; }
  chcon() { echo \"chcon \$*\" >> '$TMP_DIR/own.calls'; }
  own_tree '$TMP_DIR/own'
  grep -qxF 'chown -hRP 1110123:1120123 $TMP_DIR/own/cache' '$TMP_DIR/own.calls' || exit 4
  grep -qxF 'chmod 2771 $TMP_DIR/own/cache' '$TMP_DIR/own.calls' || exit 5
  grep -qxF 'chcon -hR u:object_r:app_data_file:s0 $TMP_DIR/own/cache' '$TMP_DIR/own.calls' || exit 6
  grep -qxF 'chown -hRP 1110123:1120123 $TMP_DIR/own/code_cache' '$TMP_DIR/own.calls' || exit 7
  grep -qxF 'chmod 2771 $TMP_DIR/own/code_cache' '$TMP_DIR/own.calls' || exit 8
  grep -qxF 'chcon -hR u:object_r:app_data_file:s0 $TMP_DIR/own/code_cache' '$TMP_DIR/own.calls' || exit 9

  # Test apply_media_attrs probes sibling GID/context (skips parent storage_file) and uses chcon -hR
  stat() {
    case \"\$*\" in
      *com.other.app*) echo '1078' ;;
      *) echo '0' ;;
    esac
  }
  : > '$TMP_DIR/media.calls'
  chown() { echo \"chown \$*\" >> '$TMP_DIR/media.calls'; }
  chmod() { :; }
  chcon() { echo \"chcon \$*\" >> '$TMP_DIR/media.calls'; return 0; }
  apply_media_attrs '$TMP_DIR/med/Android/data/com.example.app' '$TMP_DIR/med/Android/data' 'ext_data_rw' 'Android/data'
  grep -qxF 'chown -hRP 1110123:1078 $TMP_DIR/med/Android/data/com.example.app' '$TMP_DIR/media.calls' || exit 10
  grep -qxF 'chcon -hR u:object_r:media_rw_data_file:s0:c522,c768 $TMP_DIR/med/Android/data/com.example.app' '$TMP_DIR/media.calls' || exit 11
  grep -q 'restorecon' '$TMP_DIR/media.calls' && exit 12

  # Test apply_media_attrs falls back to restorecon only when no valid context can be read
  : > '$TMP_DIR/media.calls'
  apply_media_attrs '$TMP_DIR/med_empty/Android/data/com.example.app' '$TMP_DIR/med_empty/Android/data' 'ext_data_rw' 'Android/data'
  grep -qxF 'chown -hRP 1110123:ext_data_rw $TMP_DIR/med_empty/Android/data/com.example.app' '$TMP_DIR/media.calls' || exit 13
  grep -q 'restorecon' '$TMP_DIR/media.calls' || exit 14
"; then
  ok "ctx_of, own_tree (pre-existing cache/code_cache +10000/2771/chcon), and apply_media_attrs (sibling probe + restorecon fallback)"
else
  bad "ctx_of / own_tree / apply_media_attrs check failed"
fi

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
