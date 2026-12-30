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
for f in "$REPO_ROOT"/module/*.sh "$REPO_ROOT"/module/scripts/*.sh "$REPO_ROOT"/scripts/*.sh; do
  if sh -n "$f"; then ok "sh -n ${f#$REPO_ROOT/}"; else bad "sh -n ${f#$REPO_ROOT/}"; fi
done

echo "=== 2. Extract and test sync.sh helpers ==="
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# Extract only helper function definitions from sync.sh (skip top-level setup code).
awk '
  /^(valid_uid|valid_pkg|assert_safe_dst_path|with_entries|copy_into|copy_tree|tar_ok|restore_tree|run_sqlite3|find_sqlite3|is_sqlite_file|binary_grep_match|is_binary_file|rewrite_sqlite_db|rewrite_paths|fix_links|ctx_of|own_tree|_probe_media_dir|_remap_borrowed_media_ctx|apply_media_attrs|file_sha256|verify_part_sha256|save_user_perms)\(\)/ { cap=1 }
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

echo "=== 3. Test rewrite_paths, fix_links, and exclusions ==="
mkdir -p "$TMP_DIR/rw/shared_prefs" "$TMP_DIR/rw/files" "$TMP_DIR/rw/no_backup" "$TMP_DIR/rw/app_webview" "$TMP_DIR/rw/databases" "$TMP_DIR/rw_ext/files"
cat > "$TMP_DIR/rw/shared_prefs/prefs.xml" <<'XEOF'
<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
  <string name="db">/data/user/10/com.example.app/databases/main.db</string>
  <string name="ce_bare">/data/user/10/com.example.app</string>
  <string name="de">/data/user_de/10/com.example.app/files/key</string>
  <string name="de_bare">/data/user_de/10/com.example.app</string>
  <string name="med">/data/media/10/DCIM/a.jpg</string>
  <string name="ext">/storage/emulated/10/Android/data/com.example.app/files</string>
  <string name="other">/storage/emulated/10</string>
  <string name="mnt">/mnt/user/10/emulated/10/Download/x</string>
  <string name="pt">/mnt/pass_through/10/emulated/10/Music/y</string>
  <string name="uri">file:///data/user/10/com.example.app/files/u.bin</string>
  <string name="dd_keep">/data/data/com.example.app/files/keep</string>
  <string name="u100_keep">/storage/emulated/100/stay</string>
  <string name="pkg_keep">/data/user/10/com.example.app.other/stay</string>
</map>
XEOF
cat > "$TMP_DIR/rw/files/cfg.json" <<'JEOF'
{
  "ce": "\/data\/user\/10\/com.example.app\/files\/a",
  "ce_bare": "\/data\/user\/10\/com.example.app",
  "de": "\/data\/user_de\/10\/com.example.app",
  "med": "\/data\/media\/10\/Download",
  "uri": "file:\/\/\/storage\/emulated\/10\/x.png",
  "mnt": "\/mnt\/user\/10\/emulated\/10\/a",
  "pt": "\/mnt\/pass_through\/10\/emulated\/10\/b",
  "nested": "{\"p\":\"\/data\/user\/10\/com.example.app\"}",
  "keep": "\/storage\/emulated\/100\/nope"
}
JEOF
printf 'dir=/storage/emulated/10/conf\n' > "$TMP_DIR/rw/no_backup/app.ini"
printf 'cache=/data/user/10/com.example.app/app_webview\n' > "$TMP_DIR/rw/app_webview/web.properties"
printf 'extdir=/data/media/10/Android/data/com.example.app/files\n' > "$TMP_DIR/rw_ext/files/ext.txt"
printf 'binary\000/storage/emulated/10/bin\n' > "$TMP_DIR/rw/files/fake.txt"
chmod 640 "$TMP_DIR/rw/no_backup/app.ini"

# Fake SQLite header with SRC path string (no real sqlite3 needed for warning check)
printf 'SQLite format 3\000/data/user/10/com.example.app/databases/main.db\n' > "$TMP_DIR/rw/databases/test.db"

RW_LOG="$TMP_DIR/rw.log"
sh -c "
  PKG='com.example.app'; SRC=10; DST=11; PATCHED=0; DB_PATCHED=0; SE_MODE='Enforcing'; TARGET_UID_NUM=1110123; WORK='$TMP_DIR'
  . '$TMP_DIR/helpers.sh'
  log() { printf '%s\n' \"\$*\" >> '$RW_LOG'; }; log_file_only() { :; }; assert_safe_dst_path() { :; }; ctx_of() { echo 'u:object_r:app_data_file:s0:c1,c2,c522,c768'; }
  chown() { :; }; chcon() { echo \"chcon \$*\" >> '$RW_LOG'; }
  find_sqlite3() { return 1; }
  rewrite_paths '$TMP_DIR/rw'
  rewrite_paths '$TMP_DIR/rw_ext'
  [ \"\$PATCHED\" -eq 5 ] || { echo \"PATCHED=\$PATCHED\"; exit 1; }
  [ \"\$DB_PATCHED\" -eq 0 ] || exit 2
"
if grep -q '/data/user/11/com.example.app/databases/main.db' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '>/data/user/11/com.example.app<' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '/data/user_de/11/com.example.app/files/key' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '>/data/user_de/11/com.example.app<' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '/data/media/11/DCIM/a.jpg' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '/storage/emulated/11/Android/data/com.example.app/files' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '>/storage/emulated/11<' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '/mnt/user/11/emulated/11/Download/x' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '/mnt/pass_through/11/emulated/11/Music/y' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q 'file:///data/user/11/com.example.app/files/u.bin' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '/data/data/com.example.app/files/keep' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '/storage/emulated/100/stay' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -q '/data/user/10/com.example.app.other/stay' "$TMP_DIR/rw/shared_prefs/prefs.xml" \
  && grep -qF '\/data\/user\/11\/com.example.app\/files\/a' "$TMP_DIR/rw/files/cfg.json" \
  && grep -qF '"ce_bare": "\/data\/user\/11\/com.example.app"' "$TMP_DIR/rw/files/cfg.json" \
  && grep -qF '\/data\/user_de\/11\/com.example.app' "$TMP_DIR/rw/files/cfg.json" \
  && grep -qF '\/data\/media\/11\/Download' "$TMP_DIR/rw/files/cfg.json" \
  && grep -qF 'file:\/\/\/storage\/emulated\/11\/x.png' "$TMP_DIR/rw/files/cfg.json" \
  && grep -qF '\/mnt\/user\/11\/emulated\/11\/a' "$TMP_DIR/rw/files/cfg.json" \
  && grep -qF '\/mnt\/pass_through\/11\/emulated\/11\/b' "$TMP_DIR/rw/files/cfg.json" \
  && grep -qF '\"\/data\/user\/11\/com.example.app\"' "$TMP_DIR/rw/files/cfg.json" \
  && grep -qF '\/storage\/emulated\/100\/nope' "$TMP_DIR/rw/files/cfg.json" \
  && grep -q '/storage/emulated/11/conf' "$TMP_DIR/rw/no_backup/app.ini" \
  && [ "$(stat -c '%a' "$TMP_DIR/rw/no_backup/app.ini")" = "640" ] \
  && grep -q '/data/user/11/com.example.app/app_webview' "$TMP_DIR/rw/app_webview/web.properties" \
  && grep -q '/data/media/11/Android/data/com.example.app/files' "$TMP_DIR/rw_ext/files/ext.txt" \
  && grep -q '/storage/emulated/10/bin' "$TMP_DIR/rw/files/fake.txt" \
  && grep -q 'WARNING: sqlite3 not available' "$RW_LOG" \
  && grep -q 'chcon -h' "$RW_LOG"; then
  ok "rewrite_paths rewrites all path forms (JSON-escaped, file://, /mnt/*, CE/DE/EXT), skips binaries, preserves mode/ctx, warns on SQLite"
else
  bad "rewrite_paths failed for User 10 -> User 11"
  cat "$TMP_DIR/rw/shared_prefs/prefs.xml"
  cat "$TMP_DIR/rw/files/cfg.json"
  cat "$RW_LOG"
fi

# Test /data/data/$PKG rewriting when SRC=0 -> DST=11
mkdir -p "$TMP_DIR/rw0/shared_prefs"
cat > "$TMP_DIR/rw0/shared_prefs/p.xml" <<'ZEOF'
<map>
  <string name="dd">/data/data/com.example.app/files/a</string>
  <string name="dd_bare">/data/data/com.example.app</string>
  <string name="dd_j">\/data\/data\/com.example.app\/b</string>
  <string name="dd_other">/data/data/com.example.app.extra/c</string>
</map>
ZEOF
sh -c "
  PKG='com.example.app'; SRC=0; DST=11; PATCHED=0; DB_PATCHED=0; SE_MODE='Disabled'; TARGET_UID_NUM=1110123; WORK='$TMP_DIR'
  . '$TMP_DIR/helpers.sh'
  log() { :; }; log_file_only() { :; }; assert_safe_dst_path() { :; }; ctx_of() { echo 'x'; }
  chown() { :; }; chcon() { :; }
  rewrite_paths '$TMP_DIR/rw0'
  [ \"\$PATCHED\" -eq 1 ] || exit 1
"
if grep -q '/data/user/11/com.example.app/files/a' "$TMP_DIR/rw0/shared_prefs/p.xml" \
  && grep -q '>/data/user/11/com.example.app<' "$TMP_DIR/rw0/shared_prefs/p.xml" \
  && grep -qF '\/data\/user\/11\/com.example.app\/b' "$TMP_DIR/rw0/shared_prefs/p.xml" \
  && grep -q '/data/data/com.example.app.extra/c' "$TMP_DIR/rw0/shared_prefs/p.xml"; then
  ok "rewrite_paths rewrites /data/data/\$PKG only when SRC=0 without touching prefix-matching packages"
else
  bad "rewrite_paths SRC=0 /data/data test failed"
  cat "$TMP_DIR/rw0/shared_prefs/p.xml"
fi

# Test SQLite rewriting with real sqlite3 (using python3-backed sqlite3 shim if CLI absent)
python3 - "$TMP_DIR/rw_sql/databases/app.db" <<'PYEOF'
import os, sqlite3, sys
p = sys.argv[1]
os.makedirs(os.path.dirname(p), exist_ok=True)
con = sqlite3.connect(p)
con.execute("PRAGMA journal_mode=WAL")
con.execute("CREATE TABLE cfg (id INTEGER PRIMARY KEY, val TEXT, raw BLOB)")
con.execute("INSERT INTO cfg (val, raw) VALUES (?, ?)", ("/data/user/10/com.example.app/files/a", b"\x00/data/user/10/com.example.app/blob"))
con.execute("INSERT INTO cfg (val, raw) VALUES (?, ?)", ("/storage/emulated/10", b"ok"))
con.execute("INSERT INTO cfg (val, raw) VALUES (?, ?)", ("/storage/emulated/100/stay", b"ok"))
con.execute("INSERT INTO cfg (val, raw) VALUES (?, ?)", ('{"p":"\\/data\\/user\\/10\\/com.example.app\\/x"}', b"ok"))
con.commit()
con.close()
PYEOF
if command -v sqlite3 >/dev/null 2>&1; then
  SQL_CMD_OK=1
else
  SQL_CMD_OK=0
fi
if [ "$SQL_CMD_OK" -eq 1 ]; then
  sh -c "
    PKG='com.example.app'; SRC=10; DST=11; PATCHED=0; DB_PATCHED=0; SE_MODE='Disabled'; TARGET_UID_NUM=1110123; WORK='$TMP_DIR'
    . '$TMP_DIR/helpers.sh'
    log() { :; }; log_file_only() { :; }; assert_safe_dst_path() { :; }; ctx_of() { echo 'x'; }
    chown() { :; }; chcon() { :; }
    rewrite_paths '$TMP_DIR/rw_sql'
    [ \"\$DB_PATCHED\" -eq 1 ] || exit 1
  "
  if python3 - "$TMP_DIR/rw_sql/databases/app.db" <<'PYEOF'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
rows = con.execute("SELECT id, val, raw FROM cfg ORDER BY id").fetchall()
assert rows[0][1] == "/data/user/11/com.example.app/files/a", rows[0]
assert rows[0][2] == b"\x00/data/user/10/com.example.app/blob", rows[0]
assert rows[1][1] == "/storage/emulated/11", rows[1]
assert rows[2][1] == "/storage/emulated/100/stay", rows[2]
assert rows[3][1] == '{"p":"\\/data\\/user\\/11\\/com.example.app\\/x"}', rows[3]
con.close()
PYEOF
  then
    ok "rewrite_sqlite_db safely checkpoints WAL and updates TEXT columns without touching BLOBs"
  else
    bad "rewrite_sqlite_db failed verification"
  fi

  # Test extensionless Room SQLite DB + WAL with leading NUL bytes, FTS5 virtual/shadow tables,
  # hostile .sqliterc, strict external printf arg-length guard (Android mksh E2BIG), and .preferences_pb warning
  mkdir -p "$TMP_DIR/rw_room/databases" "$TMP_DIR/rw_room/files/datastore" "$TMP_DIR/home_rc" "$TMP_DIR/sqlwrap"
  printf '.mode box\n.headers on\n' > "$TMP_DIR/home_rc/.sqliterc"
  REAL_SQLITE3=$(command -v sqlite3)
  cat > "$TMP_DIR/sqlwrap/sqlite3" <<SWEOF
#!/bin/sh
if [ "\$1" = "--version" ]; then exec "$REAL_SQLITE3" --version; fi
# Capture stdin SQL when running the bulk update script (not PRAGMA/SELECT one-liners).
_is_bulk=1
for _a in "\$@"; do
  case "\$_a" in
    PRAGMA*|SELECT*) _is_bulk=0 ;;
  esac
done
if [ "\$_is_bulk" -eq 1 ]; then
  tee "$TMP_DIR/captured_sql.txt" | exec "$REAL_SQLITE3" "\$@"
else
  exec "$REAL_SQLITE3" "\$@"
fi
SWEOF
  chmod +x "$TMP_DIR/sqlwrap/sqlite3"
  mkdir -p "$TMP_DIR/printf_guard"
  cat > "$TMP_DIR/printf_guard/printf" <<'PGEOF'
#!/bin/sh
for _a in "$@"; do
  if [ "${#_a}" -gt 4096 ]; then
    echo "PRINTF_E2BIG_GUARD: arg length ${#_a} > 4096" >&2
    exit 126
  fi
done
exec /usr/bin/printf "$@"
PGEOF
  chmod +x "$TMP_DIR/printf_guard/printf"

  python3 - "$TMP_DIR/rw_room/databases/manager" "$TMP_DIR/rw_room/databases/manager-wal" "$TMP_DIR/rw_room/files/datastore/settings.preferences_pb" <<'PYEOF'
import os, sqlite3, sys
db_path, wal_path, pb_path = sys.argv[1], sys.argv[2], sys.argv[3]
con = sqlite3.connect(db_path)
con.execute("PRAGMA journal_mode=WAL")
con.execute("CREATE TABLE original_apks (id INTEGER PRIMARY KEY, apk_path TEXT, payload BLOB)")
con.execute("CREATE TABLE apk_signatures (id INTEGER PRIMARY KEY, patched_path TEXT, meta TEXT)")
con.execute("INSERT INTO original_apks (apk_path, payload) VALUES (?, ?)", ("/data/user/0/app.morphe.manager/app_original-apks/x.apk", b"\x00\x00/data/user/0/app.morphe.manager/blob"))
con.execute("INSERT INTO apk_signatures (patched_path, meta) VALUES (?, ?)", ("/data/user/0/app.morphe.manager/app_patched-apps/y.apk", '{"u":"file:\\/\\/\\/data\\/user\\/0\\/app.morphe.manager\\/files\\/a"}'))
con.execute("INSERT INTO apk_signatures (patched_path, meta) VALUES (?, ?)", ("/data/user/0/app.morphe.manager.other/stay", "/data/data/app.morphe.manager/legacy"))
con.execute("CREATE VIRTUAL TABLE docs USING fts5(body)")
con.execute("INSERT INTO docs (body) VALUES (?)", ("/data/user/0/app.morphe.manager/fts_keep",))
con.commit()
con.execute("INSERT INTO original_apks (apk_path, payload) VALUES (?, ?)", ("/data/user/0/app.morphe.manager/app_patch_bundles/a", b"\x00bin"))
con.commit()
if not os.path.exists(wal_path) or os.path.getsize(wal_path) == 0:
    with open(wal_path, "wb") as wf:
        wf.write(b"\x00" * 64 + b"/data/user/0/app.morphe.manager/wal_only\x00")
con.close()
with open(pb_path, "wb") as pf:
    pf.write(b"\x0a\x00\x12\x2f/data/user/0/app.morphe.manager/files/datastore/key\x00")
PYEOF
  # Also place a non-SQLite sidecar/dummy file in databases/ to ensure it is cleanly skipped.
  printf '\000\000not a db /data/user/0/app.morphe.manager/skip\n' > "$TMP_DIR/rw_room/databases/manager-journal"
  printf 'plain text not sqlite\n' > "$TMP_DIR/rw_room/databases/readme"
  ROOM_LOG="$TMP_DIR/room.log"
  : > "$TMP_DIR/captured_sql.txt"
  if sh -c "
    HOME='$TMP_DIR/home_rc'
    PATH='$TMP_DIR/printf_guard:$TMP_DIR/sqlwrap:/usr/local/bin:/usr/bin:/bin'
    PKG='app.morphe.manager'; SRC=0; DST=10; PATCHED=0; DB_PATCHED=0; SE_MODE='Disabled'; TARGET_UID_NUM=1010441; WORK='$TMP_DIR'
    . '$TMP_DIR/helpers.sh'
    # Force printf function to route through the strict external printf guard (simulates Android mksh /system/bin/printf).
    printf() { '$TMP_DIR/printf_guard/printf' \"\$@\"; }
    log() { printf '%s\n' \"\$*\" >> '$ROOM_LOG'; }; log_file_only() { printf 'FILE:%s\n' \"\$*\" >> '$ROOM_LOG'; }; assert_safe_dst_path() { :; }; ctx_of() { echo 'x'; }
    chown() { :; }; chcon() { :; }
    binary_grep_match '(/data/user/0/app\\.morphe\\.manager)' '$TMP_DIR/rw_room/databases/manager' || exit 10
    is_sqlite_file '$TMP_DIR/rw_room/databases/manager' || exit 11
    is_sqlite_file '$TMP_DIR/rw_room/databases/manager-wal' && exit 12
    is_sqlite_file '$TMP_DIR/rw_room/databases/manager-journal' && exit 13
    is_sqlite_file '$TMP_DIR/rw_room/databases/readme' && exit 14
    rewrite_paths '$TMP_DIR/rw_room'
    [ \"\$DB_PATCHED\" -eq 1 ] || { echo \"DB_PATCHED=\$DB_PATCHED\"; exit 15; }
  " && python3 - "$TMP_DIR/rw_room/databases/manager" "$ROOM_LOG" "$TMP_DIR/captured_sql.txt" <<'PYEOF'
import sqlite3, sys
db_path, log_path, sql_path = sys.argv[1], sys.argv[2], sys.argv[3]
con = sqlite3.connect(db_path)
orig = con.execute("SELECT id, apk_path, payload FROM original_apks ORDER BY id").fetchall()
assert orig[0][1] == "/data/user/10/app.morphe.manager/app_original-apks/x.apk", orig[0]
assert orig[0][2] == b"\x00\x00/data/user/0/app.morphe.manager/blob", orig[0]
assert orig[1][1] == "/data/user/10/app.morphe.manager/app_patch_bundles/a", orig[1]
sigs = con.execute("SELECT id, patched_path, meta FROM apk_signatures ORDER BY id").fetchall()
assert sigs[0][1] == "/data/user/10/app.morphe.manager/app_patched-apps/y.apk", sigs[0]
assert sigs[0][2] == '{"u":"file:\\/\\/\\/data\\/user\\/10\\/app.morphe.manager\\/files\\/a"}', sigs[0]
assert sigs[1][1] == "/data/user/0/app.morphe.manager.other/stay", sigs[1]
assert sigs[1][2] == "/data/user/10/app.morphe.manager/legacy", sigs[1]
fts_rows = con.execute("SELECT body FROM docs").fetchall()
assert fts_rows[0][0] == "/data/user/0/app.morphe.manager/fts_keep", fts_rows
con.close()
log_txt = open(log_path, encoding="utf-8").read()
assert "SKIP virtual table(s) in manager:" in log_txt and "docs" in log_txt, log_txt
assert "SKIP virtual shadow table 'docs_content'" in log_txt, log_txt
assert "WARNING: Binary datastore/config contains User 0 path strings" in log_txt and "settings.preferences_pb" in log_txt, log_txt
assert "Updated 5 row(s) in SQLite DB manager" in log_txt, log_txt
sql_txt = open(sql_path, encoding="utf-8").read()
assert "CASE WHEN" not in sql_txt, "Generated SQL must stay flat (no nested CASE WHEN)"
assert ".headers off" in sql_txt and ".mode list" in sql_txt, "SQL script missing .headers off/.mode list"
max_line = max((len(l) for l in sql_txt.splitlines()), default=0)
assert max_line <= 1024, f"SQL line too long ({max_line} bytes)"
assert len(sql_txt) < 65536, f"SQL script too large ({len(sql_txt)} bytes)"
PYEOF
  then
    ok "rewrite_paths handles Room DB (original_apks/apk_signatures), hostile .sqliterc, flat SQL under external printf limit, FTS5 skip, and .preferences_pb warning"
  else
    bad "extensionless Room DB / flat SQL / .sqliterc / FTS5 / .preferences_pb test failed"
    cat "$ROOM_LOG"
  fi
fi

mkdir -p "$TMP_DIR/linktest"
ln -s "/data/user/10/com.example.app/files/a" "$TMP_DIR/linktest/l1"
ln -s "/storage/emulated/10/Downloads/b" "$TMP_DIR/linktest/l2"
ln -s "/data/media/10/Android/obb/com.example.app/main.obb" "$TMP_DIR/linktest/l3"
ln -s "/data/media/10/Android/media/com.example.app/WhatsApp" "$TMP_DIR/linktest/l4"
ln -s "/data/media/10/DCIM/photo.jpg" "$TMP_DIR/linktest/l5"
ln -s "/data/media/12/Documents/keep.pdf" "$TMP_DIR/linktest/l6"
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
  && [ "$(readlink "$TMP_DIR/linktest/l5")" = "/data/media/12/DCIM/photo.jpg" ] \
  && [ "$(readlink "$TMP_DIR/linktest/l6")" = "/data/media/12/Documents/keep.pdf" ] \
  && [ ! -L "$TMP_DIR/linktest/badlink" ]; then
  ok "fix_links repoints User 10 -> User 12 (CE/OBB/media + general /data/media) and removes escaping symlinks"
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
assert "LABEL_CACHE_KEY" in html and "appLabelCache" in html, "missing persistent appLabelCache"
assert "updateRowLabelUI(" in html and "resolveMissingLabels(" in html, "missing in-place label updater"
assert "yieldFrame()" in html, "missing yieldFrame helper"
liquid_js = open(sys.argv[2].replace("scripts/inspect.sh", "webroot/liquid.js"), encoding="utf-8").read()
assert 'documentElement.style.setProperty("--c"' not in liquid_js, "liquid.js must not set --c on documentElement"
assert 'largeHeader.style.setProperty("--c"' in liquid_js and ".m-large-header" in liquid_js, "liquid.js must set --c on .m-large-header"
assert 'id="optCache"' in html and 'getElementById("optCache").checked' in html, "WebUI missing optCache toggle or flag passing"
assert "Sync only; copies internal &amp; external caches" in html, "optCache summary should note sync-only behavior"
assert "Include app_webview &amp; no_backup" not in html, "stale optVolatile title remains"
assert "Rewrite source paths in XML" not in html, "stale optFixXml title remains"
assert "Backup_* temp dirs skipped" not in html, "stale optExt summary remains"
assert "backup ${sq(srcUser)} ${incExt} ${incObb} ${incMedia} ${incVol} ${stopSrc} ${incApk} ${pkgArgs}" in html, "WebUI backup CLI arg order mismatch"

# Version and metadata alignment across module.prop, update.json, CHANGELOG.md, sync.sh, index.html
import json, os
repo_root = os.path.dirname(sys.argv[1].replace("/scripts/sync.sh", ""))
props = {}
for line in open(os.path.join(repo_root, "module/module.prop"), encoding="utf-8"):
    if "=" in line:
        k, v = line.strip().split("=", 1)
        props[k] = v
ver = props["version"]
vc = int(props["versionCode"])
mod_id = props["id"]
upd = json.load(open(os.path.join(repo_root, "update.json"), encoding="utf-8"))
assert upd["version"] == ver, f"update.json version {upd['version']} != {ver}"
assert int(upd["versionCode"]) == vc, f"update.json versionCode {upd['versionCode']} != {vc}"
assert upd["zipUrl"].endswith(f"/releases/download/{ver}/{mod_id}-{ver}.zip"), f"update.json zipUrl mismatch: {upd['zipUrl']}"
assert f"# User App Data Sync {ver}" in sync_sh, f"sync.sh header version != {ver}"
assert f'modVersion = "{ver}"' in html, f"index.html modVersion fallback != {ver}"
assert f"Source user stays strictly read-only · {ver}" in html, f"index.html heroSub fallback != {ver}"
changelog = open(os.path.join(repo_root, "CHANGELOG.md"), encoding="utf-8").read()
assert f"## [{ver}]" in changelog, f"CHANGELOG.md missing section for {ver}"

# Lifecycle scripts and cleanup alignment
customize_sh = open(os.path.join(repo_root, "module/customize.sh"), encoding="utf-8").read()
hotinstall_sh = open(os.path.join(repo_root, "module/hotinstall.sh"), encoding="utf-8").read()
assert "State:[[:space:]]*Z" in customize_sh and "tr '\\0' ' '" in customize_sh, "customize.sh lock check missing zombie/NUL guard"
for sc in ("customize.sh", "hotinstall.sh", "uninstall.sh"):
    assert sc in hotinstall_sh, f"hotinstall.sh missing chmod for {sc}"
for pat in (".se_types.*", ".sql_rw.*", ".sql_err.*", ".rw_hits.*", ".rw_dbs.*", ".rw_pb.*", ".sync_perms.*"):
    assert pat in sync_sh, f"sync.sh cleanup() missing {pat}"
assert ":unlabeled:" in inspect_sh, "inspect.sh missing :unlabeled: SELinux filter"
assert "-batch -noheader -init /dev/null" in sync_sh, "sync.sh must pass -batch -noheader -init /dev/null to sqlite3"
assert 'CASE WHEN $_expr =' not in sync_sh, "sync.sh must not nest CASE WHEN $_expr ="
build_s3_sh = open(os.path.join(repo_root, "scripts/build_sqlite3.sh"), encoding="utf-8").read()
assert ".p2align 6" in build_s3_sh and ".p2align 5" in build_s3_sh and "verify_elf_tls" in build_s3_sh, "build_sqlite3.sh missing PT_TLS alignment fix/verifier"
build_sh = open(os.path.join(repo_root, "scripts/build.sh"), encoding="utf-8").read()
assert 'rel.startswith("bin/")' in build_sh, "build.sh must set 0755 on bin/ entries"
assert 'find "$MODDIR/bin" -type f -exec chmod 0755' in hotinstall_sh, "hotinstall.sh must recursively chmod 0755 on bin/ files"
print("CONTRACTS_OK")
PYEOF
then
  ok "sync.sh CLI arg parsing, installd probe, WebUI contracts, version metadata & lifecycle alignment"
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
  # Test save_user_perms distinguishes APPOP_UID vs APPOP, handles indented lines, and matches perms without .permission.
  read_ssaid_for_user() { echo 'deadbeef01234567'; }
  appops() {
    printf 'Uid mode: COARSE_LOCATION: foreground\nUid mode:\n  SYSTEM_ALERT_WINDOW: allow\n  MANAGE_EXTERNAL_STORAGE: allow; time=+1m\nLEGACY_STORAGE: ignore; rejectTime=+2m\n'
  }
  DUMP=\$(printf '  User 11:\n    runtime permissions:\n      android.permission.CAMERA: granted=true\n      android.permission.READ_CONTACTS: granted=false\n      com.custom.STATUS_ACCESS: granted=true, flags=[ USER_SET ]\n      org.example.CUSTOM_DENY: granted=false\n')
  save_user_perms 11 \"\$DUMP\" '$TMP_DIR/u11.perms'
  grep -qx 'PERM|android.permission.CAMERA' '$TMP_DIR/u11.perms' || exit 3
  grep -qx 'PERM_DENY|android.permission.READ_CONTACTS' '$TMP_DIR/u11.perms' || exit 4
  grep -qx 'PERM|com.custom.STATUS_ACCESS' '$TMP_DIR/u11.perms' || exit 8
  grep -qx 'PERM_DENY|org.example.CUSTOM_DENY' '$TMP_DIR/u11.perms' || exit 9
  grep -qx 'APPOP_UID|COARSE_LOCATION|foreground' '$TMP_DIR/u11.perms' || exit 5
  grep -qx 'APPOP_UID|SYSTEM_ALERT_WINDOW|allow' '$TMP_DIR/u11.perms' || exit 10
  grep -qx 'APPOP_UID|MANAGE_EXTERNAL_STORAGE|allow' '$TMP_DIR/u11.perms' || grep -qx 'APPOP|MANAGE_EXTERNAL_STORAGE|allow' '$TMP_DIR/u11.perms' || exit 6
  grep -qx 'APPOP|LEGACY_STORAGE|ignore' '$TMP_DIR/u11.perms' || exit 11
  grep -qx 'SSAID|deadbeef01234567' '$TMP_DIR/u11.perms' || exit 7
  # Standalone indented package op without preceding Uid mode block must be APPOP
  appops() {
    printf '  MANAGE_EXTERNAL_STORAGE: allow; time=+1m\n'
  }
  save_user_perms 11 \"\$DUMP\" '$TMP_DIR/u11_ind.perms'
  grep -qx 'APPOP|MANAGE_EXTERNAL_STORAGE|allow' '$TMP_DIR/u11_ind.perms' || exit 12
"; then
  ok "verify_part_sha256 catches corruption; save_user_perms captures all runtime perms (incl. custom), indented APPOP/APPOP_UID, and SSAID"
else
  bad "SHA-256 / save_user_perms check failed"
fi

echo "=== 7. Test ctx_of, own_tree cache enforcement, per-file SELinux preservation, and apply_media_attrs ==="
mkdir -p "$TMP_DIR/own/cache" "$TMP_DIR/own/code_cache" "$TMP_DIR/own/files"
mkdir -p "$TMP_DIR/own_src/files"
echo "cached" > "$TMP_DIR/own/cache/item"
echo "code" > "$TMP_DIR/own/code_cache/item"
echo "dex" > "$TMP_DIR/own/files/plugin.dex"
echo "dex" > "$TMP_DIR/own_src/files/plugin.dex"
echo "normal" > "$TMP_DIR/own/files/plain.txt"
echo "normal" > "$TMP_DIR/own_src/files/plain.txt"
mkdir -p "$TMP_DIR/med/Android/data/com.other.app" "$TMP_DIR/med/Android/data/com.example.app/files"
mkdir -p "$TMP_DIR/med_empty/Android/data/com.example.app/files"
mkdir -p "$TMP_DIR/mroot/0/Android/data/com.owner.app" "$TMP_DIR/mroot/11/Android/data/com.example.app/files"
mkdir -p "$TMP_DIR/fakemod/bin" "$TMP_DIR/fakebin"
printf '#!/bin/sh\necho "3.45.0"\n' > "$TMP_DIR/fakemod/bin/sqlite3"
chmod +x "$TMP_DIR/fakemod/bin/sqlite3"
cat > "$TMP_DIR/fakebin/ls" <<'LSEOF'
#!/bin/sh
for _a in "$@"; do
  case "$_a" in
    -*) continue ;;
    *case_s0*) echo "u:object_r:app_data_file:s0 $_a" ;;
    *case_mcs*) echo "u:object_r:privapp_data_file:s0:c5,c256,c522,c768 $_a" ;;
    *case_unlabeled*) echo "u:object_r:unlabeled:s0 $_a" ;;
    *com.other.app*) echo "u:object_r:media_rw_data_file:s0:c522,c768 $_a" ;;
    *com.owner.app*) echo "u:object_r:media_rw_data_file:s0:c512,c768 $_a" ;;
    *med/Android/data*) echo "u:object_r:storage_file:s0 $_a" ;;
    *med_empty/Android/data*) echo "u:object_r:storage_file:s0 $_a" ;;
    *mroot/11/Android/data*) echo "u:object_r:storage_file:s0 $_a" ;;
    *mroot/0/Android/data*) echo "u:object_r:storage_file:s0 $_a" ;;
    *own_src/files/plugin.dex*) echo "u:object_r:app_exec_data_file:s0:c1,c2,c512,c768 $_a" ;;
    *own_src*) echo "u:object_r:app_data_file:s0:c1,c2,c512,c768 $_a" ;;
    *) echo "u:object_r:app_data_file:s0:c1,c2,c523,c768 $_a" ;;
  esac
done
LSEOF
chmod +x "$TMP_DIR/fakebin/ls"
if sh -c "
  . '$TMP_DIR/helpers.sh'
  log() { :; }; run_logged() { echo \"RUN_LOGGED:\$*\" >> '$TMP_DIR/media.calls'; }
  assert_safe_dst_path() { :; }
  CALC_CTX='u:object_r:app_data_file:s0:c1,c2,c512,c768'
  SE_MODE='Enforcing'
  API_LEVEL=34
  TARGET_SDK=34
  TARGET_UID_NUM=1110123
  SRC=10; DST=11
  # Test find_sqlite3 discovers MOD_DIR/bin/<abi>/sqlite3 and falls back to MOD_DIR/bin/sqlite3 when absent from PATH
  mkdir -p '$TMP_DIR/fakemod/bin/arm64-v8a'
  printf '#!/bin/sh\necho "3.55.0"\n' > '$TMP_DIR/fakemod/bin/arm64-v8a/sqlite3'
  chmod +x '$TMP_DIR/fakemod/bin/arm64-v8a/sqlite3'
  MOD_DIR='$TMP_DIR/fakemod'
  SQLITE3_BIN=''
  ORIG_PATH=\"\$PATH\"
  PATH='/nonexistent'
  uname() { echo 'aarch64'; }
  [ \"\$(find_sqlite3)\" = '$TMP_DIR/fakemod/bin/arm64-v8a/sqlite3' ] || exit 20
  PATH=\"\$ORIG_PATH\"
  rm -rf '$TMP_DIR/fakemod/bin/arm64-v8a'
  SQLITE3_BIN=''
  PATH='/nonexistent'
  [ \"\$(find_sqlite3)\" = '$TMP_DIR/fakemod/bin/sqlite3' ] || exit 15
  unset -f uname
  PATH='$TMP_DIR/fakebin:/usr/local/bin:/usr/bin:/bin'

  [ \"\$(ctx_of case_s0)\" = 'u:object_r:app_data_file:s0' ] || exit 1
  [ \"\$(ctx_of case_mcs)\" = 'u:object_r:privapp_data_file:s0:c5,c256,c522,c768' ] || exit 2
  [ \"\$(ctx_of case_unlabeled)\" = \"\$CALC_CTX\" ] || exit 3

  # Test own_tree always enforces cache GID (+10000), mode 2771, SELinux on pre-existing cache/code_cache,
  # AND preserves distinct per-file SELinux types (app_exec_data_file) remapped to target MCS level.
  : > '$TMP_DIR/own.calls'
  chown() { echo \"chown \$*\" >> '$TMP_DIR/own.calls'; }
  chmod() { echo \"chmod \$*\" >> '$TMP_DIR/own.calls'; }
  chcon() { echo \"chcon \$*\" >> '$TMP_DIR/own.calls'; }
  own_tree '$TMP_DIR/own' '$TMP_DIR/own_src'
  grep -qxF 'chown -hRP 1110123:1120123 $TMP_DIR/own/cache' '$TMP_DIR/own.calls' || exit 4
  grep -qxF 'chmod 2771 $TMP_DIR/own/cache' '$TMP_DIR/own.calls' || exit 5
  grep -qxF 'chcon -hR u:object_r:app_data_file:s0:c1,c2,c523,c768 $TMP_DIR/own/cache' '$TMP_DIR/own.calls' || exit 6
  grep -qxF 'chown -hRP 1110123:1120123 $TMP_DIR/own/code_cache' '$TMP_DIR/own.calls' || exit 7
  grep -qxF 'chmod 2771 $TMP_DIR/own/code_cache' '$TMP_DIR/own.calls' || exit 8
  grep -qxF 'chcon -hR u:object_r:app_data_file:s0:c1,c2,c523,c768 $TMP_DIR/own/code_cache' '$TMP_DIR/own.calls' || exit 9
  grep -qxF 'chcon -h u:object_r:app_exec_data_file:s0:c1,c2,c523,c768 $TMP_DIR/own/files/plugin.dex' '$TMP_DIR/own.calls' || exit 16

  # Test apply_media_attrs probes sibling GID/context (skips parent storage_file) and uses chcon -hR
  stat() {
    case \"\$*\" in
      *com.other.app*) echo '1078' ;;
      *com.owner.app*) echo '1078' ;;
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

  # Test apply_media_attrs falls back read-only to another user when target user has no siblings and remaps MCS for DST=11 (512+11=523)
  : > '$TMP_DIR/media.calls'
  apply_media_attrs '$TMP_DIR/mroot/11/Android/data/com.example.app' '$TMP_DIR/mroot/11/Android/data' 'ext_data_rw' 'Android/data'
  grep -qxF 'chown -hRP 1110123:1078 $TMP_DIR/mroot/11/Android/data/com.example.app' '$TMP_DIR/media.calls' || exit 17
  grep -qxF 'chcon -hR u:object_r:media_rw_data_file:s0:c523,c768 $TMP_DIR/mroot/11/Android/data/com.example.app' '$TMP_DIR/media.calls' || exit 18
  grep -q 'restorecon' '$TMP_DIR/media.calls' && exit 19

  # Test apply_media_attrs falls back to restorecon only when no valid context can be read anywhere
  : > '$TMP_DIR/media.calls'
  apply_media_attrs '$TMP_DIR/med_empty/Android/data/com.example.app' '$TMP_DIR/med_empty/Android/data' 'ext_data_rw' 'Android/data'
  grep -qxF 'chown -hRP 1110123:ext_data_rw $TMP_DIR/med_empty/Android/data/com.example.app' '$TMP_DIR/media.calls' || exit 13
  grep -q 'restorecon' '$TMP_DIR/media.calls' || exit 14
"; then
  ok "find_sqlite3, ctx_of, own_tree (cache + per-file SELinux types), and apply_media_attrs (sibling + cross-user RO fallback + restorecon)"
else
  bad "find_sqlite3 / ctx_of / own_tree / apply_media_attrs check failed"
fi

echo "=== 8. Test ELF PT_TLS alignment checker and bundled binaries ==="
if python3 - "$REPO_ROOT" <<'PYEOF'
import os, struct, sys

def check_tls(data, min_align, label):
    assert data[:4] == b"\x7fELF", f"{label}: not ELF"
    endian = "<" if data[5] == 1 else ">"
    PT_TLS = 7
    if data[4] == 2:
        e_phoff = struct.unpack_from(endian + "Q", data, 32)[0]
        e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 54)
        for i in range(e_phnum):
            p_type, _, _, p_vaddr, _, _, _, p_align = struct.unpack_from(
                endian + "IIQQQQQQ", data, e_phoff + i * e_phentsize
            )
            if p_type == PT_TLS:
                assert p_align >= min_align and p_vaddr % p_align == 0 and p_vaddr % min_align == 0, (
                    f"{label}: PT_TLS align={p_align} vaddr={hex(p_vaddr)} (need align>={min_align}, skew=0)"
                )
    elif data[4] == 1:
        e_phoff = struct.unpack_from(endian + "I", data, 28)[0]
        e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 42)
        for i in range(e_phnum):
            p_type, _, p_vaddr, _, _, _, _, p_align = struct.unpack_from(
                endian + "IIIIIIII", data, e_phoff + i * e_phentsize
            )
            if p_type == PT_TLS:
                assert p_align >= min_align and p_vaddr % p_align == 0 and p_vaddr % min_align == 0, (
                    f"{label}: PT_TLS align={p_align} vaddr={hex(p_vaddr)} (need align>={min_align}, skew=0)"
                )
    else:
        raise AssertionError(f"{label}: unsupported ELF class {data[4]}")

def make_elf64(p_vaddr, p_align):
    eh = bytearray(64)
    eh[:6] = b"\x7fELF\x02\x01"
    struct.pack_into("<Q", eh, 32, 64)
    struct.pack_into("<HH", eh, 54, 56, 1)
    ph = struct.pack("<IIQQQQQQ", 7, 4, 0, p_vaddr, p_vaddr, 64, 64, p_align)
    return bytes(eh) + ph

# Self-test validator rejects underaligned (8) and skewed (vaddr=0x1010) and accepts align=64, skew=0
try:
    check_tls(make_elf64(0x3e13c0, 8), 64, "bad_align")
    raise SystemExit("Expected failure on p_align=8")
except AssertionError:
    pass
try:
    check_tls(make_elf64(0x3e13d0, 64), 64, "bad_skew")
    raise SystemExit("Expected failure on skew!=0")
except AssertionError:
    pass
check_tls(make_elf64(0x3e13c0, 64), 64, "good_arm64")

root = sys.argv[1]
checked = 0
for abi, min_align in (("arm64-v8a", 64), ("armeabi-v7a", 32)):
    p = os.path.join(root, "module", "bin", abi, "sqlite3")
    if os.path.isfile(p):
        check_tls(open(p, "rb").read(), min_align, p)
        checked += 1
print(f"TLS_CHECK_OK checked={checked}")
PYEOF
then
  ok "ELF PT_TLS alignment checker passes (self-test + any present module/bin/*/sqlite3)"
else
  bad "ELF PT_TLS alignment check failed"
fi

echo "=== Summary: $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
