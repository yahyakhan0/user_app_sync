#!/system/bin/sh
# User App Data Sync v1.1.3
export PATH="/system/bin:/system/xbin:/vendor/bin:/data/adb/ksu/bin:$PATH"
umask 077

MODE=sync
RESTORE_TS=""
PKG=""
SRC=""
DST=""

case "${1:-}" in
  restore)
    MODE=restore
    shift
    PKG="${1:-}"
    DST="${2:-}"
    RESTORE_TS="${3:-}"
    BACKUP_TARGET=0; INC_EXT=1; FIX_XML=0; COPY_PERMS=0; INC_VOLATILE=1; STOP_SRC=0
    ;;
  batch)
    MODE=batch
    shift
    SRC="${1:-}"
    DST="${2:-}"
    BACKUP_TARGET="${3:-1}"
    INC_EXT="${4:-1}"
    FIX_XML="${5:-1}"
    COPY_PERMS="${6:-1}"
    INC_VOLATILE="${7:-0}"
    STOP_SRC="${8:-0}"
    shift 8 2>/dev/null || shift $#
    ;;
  sync)
    MODE=sync
    shift
    SRC="${1:-}"
    DST="${2:-}"
    PKG="${3:-}"
    BACKUP_TARGET="${4:-1}"
    INC_EXT="${5:-1}"
    FIX_XML="${6:-1}"
    COPY_PERMS="${7:-1}"
    INC_VOLATILE="${8:-0}"
    STOP_SRC="${9:-0}"
    ;;
  *)
    echo "ERROR: Invalid mode '${1:-}'. Use: sync|batch|restore." >&2
    exit 1
    ;;
esac

TS=$(date '+%Y%m%d_%H%M%S')
WORK="/data/adb/user_app_sync_work"
BACKUP_DIR="/data/adb/user_app_sync_backups"
LOG_DIR="/data/adb/user_app_sync_logs"

LOCK="$WORK/sync.lock"
LOG="$WORK/sync.log"
STATUS="$WORK/sync.status"
IN_ITEM_SUBSHELL=0

valid_uid() {
  case "$1" in
    0) return 0 ;;
    ''|0*|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

valid_pkg() {
  case "$1" in
    ''|.*|*.|*..*|*[!A-Za-z0-9._]*) return 1 ;;
    *.*) return 0 ;;
    *) return 1 ;;
  esac
}

if [ "$MODE" = "batch" ]; then
  SAFE_PKG="batch"
else
  SAFE_PKG=$(echo "${PKG:-unknown}" | tr -cd 'a-zA-Z0-9._-')
  [ -z "$SAFE_PKG" ] && SAFE_PKG="unknown"
fi
SAFE_DST=$(echo "${DST:-x}" | tr -cd '0-9')
[ -z "$SAFE_DST" ] && SAFE_DST="x"

mkdir -p "$WORK" "$BACKUP_DIR" "$LOG_DIR"
chmod 0700 "$WORK" "$BACKUP_DIR" "$LOG_DIR" 2>/dev/null

RUN_LOG="$LOG_DIR/${MODE}_${SAFE_PKG}_u${SAFE_DST}_${TS}.log"
LATEST="$LOG_DIR/latest_sync.log"

if ! mkdir "$LOCK" 2>/dev/null; then
  OLD_PID=$(cat "$LOCK/pid" 2>/dev/null)
  if [ -z "$OLD_PID" ]; then
    sleep 1
    OLD_PID=$(cat "$LOCK/pid" 2>/dev/null)
  fi
  if [ -n "$OLD_PID" ] && [ -d "/proc/$OLD_PID" ] \
    && ! grep -q 'State:[[:space:]]*Z' "/proc/$OLD_PID/status" 2>/dev/null \
    && tr '\0' ' ' 2>/dev/null < "/proc/$OLD_PID/cmdline" | grep -q 'sync\.sh'; then
    echo "ERROR: Another job is already running (PID $OLD_PID)." >&2
    exit 1
  fi
  rm -rf "$LOCK"
  mkdir "$LOCK" || exit 1
fi
echo $$ > "$LOCK/pid"
rm -f "$WORK/sync.start_ts"
: > "$LOG"
: > "$RUN_LOG"
: > "$LATEST"
chmod 0600 "$RUN_LOG" "$LATEST" 2>/dev/null
exec 2>>"$RUN_LOG"
echo "RUNNING" > "$STATUS"

cleanup() {
  [ "${IN_ITEM_SUBSHELL:-0}" = "1" ] && return 0
  rm -f "$WORK/sockets" "$WORK/sockets.raw" "$WORK/sync.start_ts"
  [ "$(cat "$STATUS" 2>/dev/null)" = "RUNNING" ] && echo "FAILED" > "$STATUS"
  rm -rf "$LOCK"
}
trap cleanup EXIT
trap 'exit 1' INT TERM
trap '' HUP

write_all() {
  printf '%s\n' "$*" >> "$LOG"
  printf '%s\n' "$*" >> "$RUN_LOG"
  printf '%s\n' "$*" >> "$LATEST"
}

log() {
  write_all "[$(date '+%H:%M:%S')] $*"
}

log_file_only() {
  printf '%s\n' "$*" >> "$RUN_LOG"
  printf '%s\n' "$*" >> "$LATEST"
}

run_logged() {
  DESC="$1"
  shift
  log "CMD ($DESC): $*"
  OUT=$("$@" 2>&1)
  RC=$?
  if [ -n "$OUT" ]; then
    printf '%s\n' "$OUT" | while IFS= read -r l; do
      write_all "  | $l"
    done
  fi
  log "RC=$RC ($DESC)"
  return $RC
}

fail() {
  log "ERROR: $*"
  if [ "${IN_ITEM_SUBSHELL:-0}" != "1" ]; then
    echo "FAILED" > "$STATUS"
  fi
  exit 1
}

check_user_unlocked() {
  U_ID="$1"
  PM_U="$2"
  DU_U="$3"
  if printf '%s\n' "$DU_U" | grep -qE 'State:|Started users state:'; then
    printf '%s\n' "$DU_U" | awk -v uid="$U_ID" '
      /UserInfo\{[0-9]+:/ {
        s = $0
        sub(/.*UserInfo\{/, "", s)
        sub(/:.*/, "", s)
        cur = s
      }
      cur == uid && /State:[[:space:]]*RUNNING_UNLOCKED/ { ok = 1 }
      /Started users state:/ {
        if ((" " $0 " ") ~ ("[^0-9]" uid "=(RUNNING_UNLOCKED|3)([^0-9]|$)")) ok = 1
      }
      END { exit(ok ? 0 : 1) }
    '
    return $?
  fi
  printf '%s\n' "$PM_U" | grep -qE "UserInfo\{${U_ID}:.*running"
}

assert_safe_dst_path() {
  P="$1"
  [ -n "$P" ] || fail "SAFETY ABORT: Empty path."
  valid_pkg "$PKG" || fail "SAFETY ABORT: Invalid package ($PKG)."
  valid_uid "$DST" || fail "SAFETY ABORT: Invalid Target User ($DST)."
  if [ "$MODE" != "restore" ]; then
    valid_uid "$SRC" || fail "SAFETY ABORT: Invalid Source User ($SRC)."
    [ "$SRC" != "$DST" ] || fail "SAFETY ABORT: Source and Target cannot be the same user ($SRC)."
    case "$P" in
      "/data/user/$SRC"|"/data/user/$SRC/"*|"/data/user_de/$SRC"|"/data/user_de/$SRC/"*|"/data/media/$SRC"|"/data/media/$SRC/"*|"/storage/emulated/$SRC"|"/storage/emulated/$SRC/"*)
        fail "SAFETY ABORT: Refusing write to read-only Source User $SRC path ($P)."
        ;;
    esac
  fi
  case "$P" in
    /data/data|/data/data/*|*/..|*/../*)
      fail "SAFETY ABORT: Refusing write on path ($P)."
      ;;
  esac
  case "$P" in
    "/data/user/$DST/$PKG"|"/data/user/$DST/$PKG/"*|"/data/user_de/$DST/$PKG"|"/data/user_de/$DST/$PKG/"*|"/data/media/$DST/Android/data/$PKG"|"/data/media/$DST/Android/data/$PKG/"*)
      ;;
    *)
      fail "SAFETY ABORT: Path outside Target User $DST app sandbox ($P)."
      ;;
  esac
}

avail_data_kb() {
  df -Pk /data 2>/dev/null | awk 'NR==2 && $4 ~ /^[0-9]+$/ { print $4; exit }'
}

check_free_space() {
  NEED_KB="${1:-65536}"
  FREE_KB=$(avail_data_kb)
  [ -n "$FREE_KB" ] || return 0
  if [ "$FREE_KB" -lt "$NEED_KB" ] 2>/dev/null; then
    fail "Insufficient free space on /data (${FREE_KB}KB available, need >= ${NEED_KB}KB). User $DST was not touched."
  fi
}

# Run "$2..." inside app dir $1 with the top-level entries worth keeping appended.
# Returns 3 when there is nothing to keep.
with_entries() {
  (
    SRC_DIR="$1"
    shift
    cd "$SRC_DIR" || exit 1
    BASE_ARGS=$#
    for e in * .[!.]* ..?*; do
      [ -e "$e" ] || [ -L "$e" ] || continue
      case "$e" in
        cache|code_cache) continue ;;
        lib) case "$SRC_DIR" in /data/media/*) ;; *) continue ;; esac ;;
        app_webview|no_backup) [ "$INC_VOLATILE" = "1" ] || continue ;;
      esac
      set -- "$@" "./$e"
    done
    [ $# -gt "$BASE_ARGS" ] || exit 3
    "$@"
  )
}

list_files() { find "$@" \( -type f -o -type l \) 2>/dev/null; }

has_files() { [ -d "$1" ] && [ -n "$(with_entries "$1" list_files | head -n 1)" ]; }

tree_kb() {
  [ -d "$1" ] || { echo 0; return; }
  with_entries "$1" du -sk 2>/dev/null | awk '{ s += $1 } END { print s + 0 }'
}

copy_into() {
  D="$1"
  shift
  for e in "$@"; do
    cp -a "$e" "$D/" || return 1
  done
}

# Direct folder copy: no archive, no compression. Ownership/SELinux are fixed afterwards.
copy_tree() {
  [ -d "$1" ] || return 0
  assert_safe_dst_path "$2"
  mkdir -p "$2" || return 1
  [ ! -L "$2" ] || { log "SAFETY ABORT: $2 is a symlink."; return 1; }
  log "Copying $1 -> $2"
  with_entries "$1" copy_into "$2"
  case $? in
    0) find "$2" \( -type s -o -type p \) -delete >/dev/null 2>&1; return 0 ;;
    3) return 0 ;;
    *) return 1 ;;
  esac
}

tar_ok() {
  case "$1" in
    *.gz) tar -tzf "$1" >/dev/null 2>&1 ;;
    *) tar -tf "$1" >/dev/null 2>&1 ;;
  esac
}

# New restore points are .tar; ones made by v1.0.8 are .tar.gz.
part_file() {
  if [ -f "$1_$2.tar" ]; then echo "$1_$2.tar"
  elif [ -f "$1_$2.tar.gz" ]; then echo "$1_$2.tar.gz"
  fi
}

backup_tree() {
  [ -d "$2" ] || return 0
  log "Backing up $1..."
  ( cd "$2" && find . \( -type s -o -type p \) ) > "$WORK/sockets.raw" 2>/dev/null
  { cat "$WORK/sockets.raw"; sed 's|^\./||' "$WORK/sockets.raw"; } > "$WORK/sockets"
  with_entries "$2" tar -cf "$3" -X "$WORK/sockets"
  case $? in
    0) ;;
    3) return 0 ;;
    *) rm -f "$3"; fail "Could not back up $2. Target app data has not been touched." ;;
  esac
  tar_ok "$3" || { rm -f "$3"; fail "Backup failed verification ($3). Target app data has not been touched."; }
}

wipe_dir() {
  assert_safe_dst_path "$1"
  [ -d "$1" ] && [ ! -L "$1" ] || return 0
  for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    case "${e##*/}" in
      lib) case "$1" in /data/media/*) rm -rf "$e" ;; esac ;;
      cache|code_cache) [ -d "$e" ] && [ ! -L "$e" ] && rm -rf "$e"/* "$e"/.[!.]* "$e"/..?* ;;
      *) rm -rf "$e" ;;
    esac
  done
}

restore_tree() {
  [ -n "$1" ] && [ -f "$1" ] || return 0
  assert_safe_dst_path "$2"
  mkdir -p "$2" || return 1
  [ ! -L "$2" ] || { log "SAFETY ABORT: $2 is a symlink."; return 1; }
  log "Extracting into $2..."
  case "$1" in
    *.gz) tar -xzf "$1" -C "$2" || return 1 ;;
    *) tar -xf "$1" -C "$2" || return 1 ;;
  esac
}

fix_links() {
  assert_safe_dst_path "$1"
  [ -d "$1" ] && [ ! -L "$1" ] || return 0
  find "$1" -type l | while IFS= read -r link; do
    [ "$link" = "$1/lib" ] && continue
    TGT=$(readlink "$link")
    case "$TGT" in
      /*) ABS="$TGT" ;;
      ..|../*|*/..|*/../*) ABS=$(readlink -f "$link" 2>/dev/null) ;;
      *) continue ;;
    esac
    NEW=""
    case "$ABS" in
      */..|*/../*) ;;
      "/data/data/$PKG"|"/data/data/$PKG/"*)
        [ "$SRC" = "0" ] && NEW="$DST_CE${ABS#/data/data/$PKG}"
        [ "$DST" = "0" ] && continue
        ;;
      "/data/user/$SRC/$PKG"|"/data/user/$SRC/$PKG/"*) NEW="$DST_CE${ABS#/data/user/$SRC/$PKG}" ;;
      "/data/user_de/$SRC/$PKG"|"/data/user_de/$SRC/$PKG/"*) NEW="$DST_DE${ABS#/data/user_de/$SRC/$PKG}" ;;
      "/data/media/$SRC/Android/data/$PKG"|"/data/media/$SRC/Android/data/$PKG/"*) NEW="$DST_EXT${ABS#/data/media/$SRC/Android/data/$PKG}" ;;
      "/storage/emulated/$SRC/"*) NEW="/storage/emulated/$DST/${ABS#/storage/emulated/$SRC/}" ;;
      "$DST_CE"|"$DST_CE/"*|"$DST_DE"|"$DST_DE/"*|"$DST_EXT"|"$DST_EXT/"*) continue ;;
      "/storage/emulated/$DST/"*|/storage/self/*|/sdcard|/sdcard/*) continue ;;
      /data/app/*|/system/*|/system_ext/*|/product/*|/vendor/*|/apex/*|/odm/*|/oem/*) continue ;;
    esac
    rm -f "$link"
    if [ -n "$NEW" ]; then
      ln -s "$NEW" "$link"
      log "Repointed link: $link -> $NEW"
    else
      log "SAFETY: Removed link leading outside the app ($link -> $TGT)"
    fi
  done
}

ctx_of() {
  C=$(ls -Zd "$1" 2>/dev/null | tr ' ' '\n' | grep '^u:object_r:' | grep ':s0:c' | head -n 1)
  echo "${C:-$CALC_CTX}"
}

own_tree() {
  assert_safe_dst_path "$1"
  [ -d "$1" ] && [ ! -L "$1" ] || return 0
  CTX=$(ctx_of "$1")
  log "Target SELinux context for $1: $CTX"
  chown -h "$TARGET_UID_NUM:$TARGET_UID_NUM" "$1"
  chmod 700 "$1"
  [ "$SE_MODE" != "Disabled" ] && chcon -h "$CTX" "$1"
  for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    case "${e##*/}" in cache|code_cache|lib) continue ;; esac
    chown -hRP "$TARGET_UID_NUM:$TARGET_UID_NUM" "$e"
    [ "$SE_MODE" != "Disabled" ] && chcon -hR "$CTX" "$e"
  done
}

save_target_perms() {
  DUMP="$1"
  OUT_FILE="$2"
  : > "$OUT_FILE"
  printf '%s\n' "$DUMP" | awk -v u="User $DST:" '
    $0 ~ "^[[:space:]]*" u { in_u=1; next }
    in_u && /^[[:space:]]*User [0-9]+:/ { exit }
    in_u && /runtime permissions:/ { in_p=1; next }
    in_u && in_p && /^[[:space:]]*(install permissions|gids|sharedUser|overlay|Queries|declared permissions|requested permissions):/ { in_p=0; next }
    in_u && in_p && /^[[:space:]]*[A-Za-z0-9_.]+\.permission\.[A-Za-z0-9_]+:/ && /granted=true/ {
      gsub(/^[[:space:]]+/, ""); split($1, a, ":"); print "PERM|" a[1]
    }
  ' >> "$OUT_FILE"
  for op in MANAGE_EXTERNAL_STORAGE REQUEST_INSTALL_PACKAGES; do
    OP_DST=$(appops get --user "$DST" "$PKG" "$op" 2>&1)
    if printf '%s\n' "$OP_DST" | grep -qw 'allow'; then
      echo "APPOP|$op" >> "$OUT_FILE"
    fi
  done
  [ -s "$OUT_FILE" ] || rm -f "$OUT_FILE"
}

restore_saved_perms() {
  PF="$1"
  [ -f "$PF" ] || return 0
  RESTORED_PERMS=0
  while IFS='|' read -r kind val; do
    case "$kind" in
      PERM)
        pm grant --user "$DST" "$PKG" "$val" >/dev/null 2>&1 && RESTORED_PERMS=$((RESTORED_PERMS + 1))
        ;;
      APPOP)
        appops set --user "$DST" "$PKG" "$val" allow >/dev/null 2>&1 && log "Restored AppOp $val to User $DST"
        ;;
    esac
  done < "$PF"
  log "Restored $RESTORED_PERMS saved permission(s)."
}

finish_tree_attrs() {
  fix_links "$DST_CE"
  fix_links "$DST_DE"
  fix_links "$DST_EXT"
  own_tree "$DST_CE"
  own_tree "$DST_DE"
  if [ "$1" = "1" ] && [ -d "$DST_EXT" ]; then
    EXT_GID=$(stat -c '%g' "/data/media/$DST/Android/data" 2>/dev/null)
    [ -n "$EXT_GID" ] && [ "$EXT_GID" != "0" ] || EXT_GID="ext_data_rw"
    log "Detected Android/data GID=$EXT_GID"
    chown -hRP "$TARGET_UID_NUM:$EXT_GID" "$DST_EXT"
    find "$DST_EXT" -type d -exec chmod 2770 {} +
    find "$DST_EXT" -type f -exec chmod 660 {} +
    if [ "$SE_MODE" != "Disabled" ]; then
      run_logged "restorecon Android/data" restorecon -RF "$DST_EXT" || true
    fi
  fi
}

rollback_prewipe() {
  RB_PREFIX="$1"
  [ -f "${RB_PREFIX}.set" ] || return 1
  log "ATTEMPTING ROLLBACK to pre-wipe backup ($RB_PREFIX)..."
  am force-stop --user "$DST" "$PKG" >/dev/null 2>&1 || true
  wipe_dir "$DST_CE"
  wipe_dir "$DST_DE"
  wipe_dir "$DST_EXT"
  restore_tree "$(part_file "$RB_PREFIX" ce)" "$DST_CE" || return 1
  restore_tree "$(part_file "$RB_PREFIX" de)" "$DST_DE" || return 1
  restore_tree "$(part_file "$RB_PREFIX" ext)" "$DST_EXT" || return 1
  RB_EXT=0
  [ -z "$(part_file "$RB_PREFIX" ext)" ] || RB_EXT=1
  finish_tree_attrs "$RB_EXT"
  restore_saved_perms "${RB_PREFIX}.perms"
  log "ROLLED BACK User $DST cleanly to pre-wipe backup."
  return 0
}

# $1 = copy (straight from User 0) | restore (backup set $2); $3 = rollback prefix
apply_data() {
  HOW="$1"
  SET_PREFIX="$2"
  RB_PREFIX="${3:-}"

  assert_safe_dst_path "$DST_CE"
  assert_safe_dst_path "$DST_DE"
  assert_safe_dst_path "$DST_EXT"

  [ ! -L "$DST_CE" ] || fail "SAFETY ABORT: $DST_CE is a symlink."
  [ ! -L "$DST_DE" ] || fail "SAFETY ABORT: $DST_DE is a symlink."
  [ ! -L "$DST_EXT" ] || fail "SAFETY ABORT: $DST_EXT is a symlink."

  # With Android/data sync off, set the target folder aside so pm clear cannot delete it.
  [ "$INC_EXT" = "1" ] || [ ! -d "$DST_EXT" ] || mv "$DST_EXT" "$DST_EXT.keep" || fail "Could not set aside Android/data. User $DST was not touched."
  run_logged "pm clear user $DST" pm clear --user "$DST" "$PKG"
  CLEAR_RC=$?
  [ ! -d "$DST_EXT.keep" ] || { rm -rf "$DST_EXT"; mv "$DST_EXT.keep" "$DST_EXT"; }
  [ "$CLEAR_RC" -eq 0 ] || fail "pm clear failed."
  wipe_dir "$DST_CE"
  wipe_dir "$DST_DE"
  [ "$INC_EXT" != "1" ] || wipe_dir "$DST_EXT"

  OK=1
  HAS_EXT=0
  if [ "$HOW" = "copy" ]; then
    copy_tree "$SRC_CE" "$DST_CE" && copy_tree "$SRC_DE" "$DST_DE" || OK=0
    if [ "$OK" = "1" ] && [ "$INC_EXT" = "1" ]; then
      copy_tree "$SRC_EXT" "$DST_EXT" || OK=0
      HAS_EXT=1
    fi
  else
    A_EXT=$(part_file "$SET_PREFIX" ext)
    restore_tree "$(part_file "$SET_PREFIX" ce)" "$DST_CE" \
      && restore_tree "$(part_file "$SET_PREFIX" de)" "$DST_DE" \
      && restore_tree "$A_EXT" "$DST_EXT" || OK=0
    [ -z "$A_EXT" ] || HAS_EXT=1
  fi

  if [ "$OK" != "1" ]; then
    if [ -n "$RB_PREFIX" ] && rollback_prewipe "$RB_PREFIX"; then
      fail "Copy failed; rolled back User $DST to pre-wipe backup."
    fi
    fail "Copy into User $DST failed."
  fi

  finish_tree_attrs "$HAS_EXT"
}

rewrite_xml() {
  [ -d "$1/shared_prefs" ] && [ ! -L "$1/shared_prefs" ] && [ ! -L "$1" ] || return 0
  CTX=$(ctx_of "$1")
  ESC_PKG=$(printf '%s' "$PKG" | sed 's/\./\\./g')
  for xml in "$1/shared_prefs/"*.xml; do
    [ -f "$xml" ] && [ ! -L "$xml" ] || continue
    assert_safe_dst_path "$xml"
    head -n 5 "$xml" 2>/dev/null | grep -qE '<\?xml|<map' || continue
    if [ "$SRC" = "0" ]; then
      MATCH_RE="/data/user/${SRC}/|/data/user_de/${SRC}/|/data/data/${ESC_PKG}([/<\"&[:space:]]|$)|/storage/emulated/${SRC}([/<\"&[:space:]]|$)"
      SED_EXPR="s|/data/user/${SRC}/|/data/user/${DST}/|g; s|/data/user_de/${SRC}/|/data/user_de/${DST}/|g; s|/data/data/${ESC_PKG}/|/data/user/${DST}/${PKG}/|g; s|/data/data/${ESC_PKG}\([<\"&[:space:]]\)|/data/user/${DST}/${PKG}\1|g; s|/data/data/${ESC_PKG}$|/data/user/${DST}/${PKG}|g; s|/storage/emulated/${SRC}/|/storage/emulated/${DST}/|g; s|/storage/emulated/${SRC}\([<\"&[:space:]]\)|/storage/emulated/${DST}\1|g; s|/storage/emulated/${SRC}$|/storage/emulated/${DST}|g"
    else
      MATCH_RE="/data/user/${SRC}/|/data/user_de/${SRC}/|/storage/emulated/${SRC}([/<\"&[:space:]]|$)"
      SED_EXPR="s|/data/user/${SRC}/|/data/user/${DST}/|g; s|/data/user_de/${SRC}/|/data/user_de/${DST}/|g; s|/storage/emulated/${SRC}/|/storage/emulated/${DST}/|g; s|/storage/emulated/${SRC}\([<\"&[:space:]]\)|/storage/emulated/${DST}\1|g; s|/storage/emulated/${SRC}$|/storage/emulated/${DST}|g"
    fi
    MATCHES=$(grep -nE "$MATCH_RE" "$xml" 2>/dev/null)
    [ -n "$MATCHES" ] || continue
    log_file_only "--- XML REWRITE MATCHES IN ${xml##*/} ---"
    log_file_only "$MATCHES"
    sed -i "$SED_EXPR" "$xml"
    chown -h "$TARGET_UID_NUM:$TARGET_UID_NUM" "$xml"
    chmod 660 "$xml"
    [ "$SE_MODE" != "Disabled" ] && chcon -h "$CTX" "$xml"
    PATCHED=$((PATCHED + 1))
    log "Rewrote User $SRC paths -> User $DST in Target ${xml##*/}"
  done
}

run_one_pkg() {
  PKG="$1"
  ITEM_MODE="$2"
  ITEM_RESTORE_TS="${3:-}"
  ITEM_TS=$(date '+%Y%m%d_%H%M%S')

  valid_pkg "$PKG" || fail "Invalid package name: $PKG"
  if [ "$ITEM_MODE" = "restore" ]; then
    echo "$ITEM_RESTORE_TS" | grep -qxE '[0-9]{8}_[0-9]{6}' || fail "Invalid backup timestamp."
  fi

  USERS_NOW=$(pm list users 2>&1)
  DU_NOW=$(dumpsys user 2>/dev/null)
  if [ "$ITEM_MODE" = "sync" ]; then
    check_user_unlocked "$SRC" "$USERS_NOW" "$DU_NOW" || fail "Source User $SRC is not running/unlocked."
  fi
  check_user_unlocked "$DST" "$USERS_NOW" "$DU_NOW" || fail "Target User $DST is not unlocked. Switch to User $DST and unlock it first."
  [ -d "/data/user/$DST" ] || fail "/data/user/$DST is missing or encrypted."

  if [ "$ITEM_MODE" = "sync" ]; then
    pm list packages --user "$SRC" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" || fail "$PKG is not installed in Source User $SRC."
  else
    pm list packages --user "$DST" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" || fail "$PKG is not installed in User $DST."
  fi

  PKG_DUMP=$(dumpsys package "$PKG" 2>&1)
  log_file_only "--- DUMPSYS PACKAGE SNIPPET ($PKG) ---"
  log_file_only "$(printf '%s\n' "$PKG_DUMP" | grep -E 'appId=|userId=|codePath=|User '"${SRC:-0}"':|User '"$DST"':|installed=' | head -n 30)"

  APP_ID=$(printf '%s\n' "$PKG_DUMP" | sed -n 's/.*appId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  [ -z "$APP_ID" ] && APP_ID=$(printf '%s\n' "$PKG_DUMP" | sed -n 's/.*userId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  echo "$APP_ID" | grep -qE '^[0-9]+$' || fail "Could not determine appId for $PKG."
  [ "$APP_ID" -ge 10000 ] || fail "Refusing system-UID package ($PKG, appId=$APP_ID < 10000)."

  SRC_CE=""
  SRC_DE=""
  SRC_EXT=""
  if [ "$ITEM_MODE" = "sync" ]; then
    SRC_CE="/data/user/$SRC/$PKG"
    SRC_DE="/data/user_de/$SRC/$PKG"
    SRC_EXT="/data/media/$SRC/Android/data/$PKG"
  fi
  DST_CE="/data/user/$DST/$PKG"
  DST_DE="/data/user_de/$DST/$PKG"
  DST_EXT="/data/media/$DST/Android/data/$PKG"

  APP_NUM=$((APP_ID - 10000))
  TARGET_UID_NUM=$((DST * 100000 + APP_ID))
  TARGET_UID_NAME="u${DST}_a${APP_NUM}"
  SE_REF="${SRC_CE:-$DST_CE}"
  SRC_SE_TYPE=$(ls -Zd "$SE_REF" 2>/dev/null | tr ' ' '\n' | sed -n 's/^u:object_r:\([^:]*\):.*/\1/p' | head -n 1)
  CALC_CTX="u:object_r:${SRC_SE_TYPE:-app_data_file}:s0:c$((APP_NUM % 256)),c$((256 + APP_NUM / 256 % 256)),c$((512 + DST % 256)),c$((768 + DST / 256 % 256))"

  SE_MODE=$(getenforce 2>/dev/null || echo "Unknown")
  log "Verified $PKG | appId=$APP_ID | Target UID=$TARGET_UID_NAME ($TARGET_UID_NUM) | SELinux=$SE_MODE"

  assert_safe_dst_path "$DST_CE"
  assert_safe_dst_path "$DST_DE"
  assert_safe_dst_path "$DST_EXT"

  check_free_space 65536

  B=""
  PREWIPE_CREATED=""

  if [ "$ITEM_MODE" = "sync" ]; then
    log_file_only "--- PRE-SYNC SOURCE USER $SRC CONTENTS (READ-ONLY) ---"
    log_file_only "$(ls -laZ "$SRC_CE" 2>&1)"
    [ -d "$SRC_CE" ] || fail "Source CE directory missing: $SRC_CE"

    run_logged "stop target" am force-stop --user "$DST" "$PKG" || true
    if [ "$STOP_SRC" = "1" ]; then
      run_logged "force-stop Source User $SRC app (opted in)" am force-stop --user "$SRC" "$PKG" || true
    fi
    sleep 0.3

    if ! has_files "$SRC_CE" && ! has_files "$SRC_DE" && ! { [ "$INC_EXT" = "1" ] && has_files "$SRC_EXT"; }; then
      fail "Source User $SRC has no app data to copy for $PKG, so User $DST was not wiped."
    fi
    if [ "$INC_EXT" = "1" ] && has_files "$SRC_EXT" && [ ! -d "/data/media/$DST/Android/data" ]; then
      fail "/data/media/$DST/Android/data is missing. Open User $DST once, then retry. App data was not touched."
    fi

    if ! pm list packages --user "$DST" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG"; then
      run_logged "install-existing user $DST" pm install-existing --user "$DST" "$PKG" || fail "pm install-existing failed for $PKG."
      pm list packages --user "$DST" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" || fail "$PKG still absent in User $DST after install-existing."
    else
      log "$PKG is already installed in User $DST."
    fi
  else
    B="$BACKUP_DIR/${PKG}_u${DST}_prewipe_${ITEM_RESTORE_TS}"
    [ -f "$B.set" ] || fail "No complete backup set found for $ITEM_RESTORE_TS."
    for part in $(cat "$B.set"); do
      case "$part" in
        ce|de|ext) ;;
        *) fail "Corrupt backup set metadata ($part). Nothing was changed." ;;
      esac
      F=$(part_file "$B" "$part")
      [ -n "$F" ] && tar_ok "$F" || fail "Backup part '$part' is missing or damaged. Nothing was changed."
    done
    if [ -n "$(part_file "$B" ext)" ] && [ ! -d "/data/media/$DST/Android/data" ]; then
      fail "/data/media/$DST/Android/data is missing. Open User $DST once, then retry. App data was not touched."
    fi
    run_logged "stop target" am force-stop --user "$DST" "$PKG" || true
  fi

  if [ "$BACKUP_TARGET" = "1" ]; then
    B="$BACKUP_DIR/${PKG}_u${DST}_prewipe_${ITEM_TS}"
    WANT_VOLATILE="$INC_VOLATILE"
    INC_VOLATILE=1
    if has_files "$DST_CE" || has_files "$DST_DE" || has_files "$DST_EXT"; then
      check_free_space $(( $(tree_kb "$DST_CE") + $(tree_kb "$DST_DE") + $(tree_kb "$DST_EXT") + 65536 ))
      backup_tree "Target internal data" "$DST_CE" "${B}_ce.tar"
      backup_tree "Target device-protected data" "$DST_DE" "${B}_de.tar"
      backup_tree "Target Android/data" "$DST_EXT" "${B}_ext.tar"
    fi
    INC_VOLATILE="$WANT_VOLATILE"
    PARTS=""
    for part in ce de ext; do
      [ -f "${B}_$part.tar" ] && PARTS="$PARTS $part"
    done
    if [ -n "$PARTS" ]; then
      echo "$PARTS" > "$B.set"
      save_target_perms "$PKG_DUMP" "${B}.perms"
      PREWIPE_CREATED="$B"
    fi
  fi

  COPY_KB=0
  if [ "$ITEM_MODE" = "sync" ]; then
    COPY_KB=$(( $(tree_kb "$SRC_CE") + $(tree_kb "$SRC_DE") ))
    [ "$INC_EXT" != "1" ] || COPY_KB=$(( COPY_KB + $(tree_kb "$SRC_EXT") ))
  else
    for part in ce de ext; do
      F=$(part_file "$B" "$part")
      [ -z "$F" ] || COPY_KB=$(( COPY_KB + $(du -sk "$F" | awk '{print $1}') * 2 ))
    done
  fi
  check_free_space $(( COPY_KB + 32768 ))

  if [ "$ITEM_MODE" = "sync" ]; then
    log "Copying ~$(( COPY_KB / 1024 )) MB from User $SRC -> User $DST..."
    apply_data copy "" "$PREWIPE_CREATED"
  else
    apply_data restore "$B" ""
  fi

  if [ "$FIX_XML" = "1" ]; then
    PATCHED=0
    rewrite_xml "$DST_CE"
    rewrite_xml "$DST_DE"
    [ "$PATCHED" -eq 0 ] && log "No hardcoded User $SRC XML paths found."
  fi

  if [ "$ITEM_MODE" = "restore" ]; then
    restore_saved_perms "${B}.perms"
  elif [ "$COPY_PERMS" = "1" ]; then
    log "Mirroring runtime permissions from User $SRC to User $DST..."
    GRANTED_COUNT=0
    PERMS=$(printf '%s\n' "$PKG_DUMP" | awk -v u="User $SRC:" '
      $0 ~ "^[[:space:]]*" u { in_u=1; next }
      in_u && /^[[:space:]]*User [0-9]+:/ { exit }
      in_u && /runtime permissions:/ { in_p=1; next }
      in_u && in_p && /^[[:space:]]*(install permissions|gids|sharedUser|overlay|Queries|declared permissions|requested permissions):/ { in_p=0; next }
      in_u && in_p && /^[[:space:]]*[A-Za-z0-9_.]+\.permission\.[A-Za-z0-9_]+:/ && /granted=true/ {
        gsub(/^[[:space:]]+/, ""); split($1, a, ":"); print a[1]
      }
    ')
    for perm in $PERMS; do
      if pm grant --user "$DST" "$PKG" "$perm" >/dev/null 2>&1; then
        GRANTED_COUNT=$((GRANTED_COUNT + 1))
        log_file_only "  GRANTED: $perm"
      else
        log_file_only "  SKIPPED (non-grantable/default): $perm"
      fi
    done
    for op in MANAGE_EXTERNAL_STORAGE REQUEST_INSTALL_PACKAGES; do
      OP_SRC=$(appops get --user "$SRC" "$PKG" "$op" 2>&1)
      log_file_only "  AppOp User $SRC $op: $OP_SRC"
      if printf '%s\n' "$OP_SRC" | grep -qw 'allow'; then
        appops set --user "$DST" "$PKG" "$op" allow >/dev/null 2>&1 && log "Granted AppOp $op to User $DST"
      fi
    done
    log "Mirrored $GRANTED_COUNT runtime permission(s)."
  fi

  log_file_only "--- POST-SYNC TOP LEVEL (ls -laZ) ---"
  log_file_only "$(ls -laZ "$DST_CE" "$DST_DE" 2>&1)"

  CE_CTX=$(ctx_of "$DST_CE")
  BAD_LINES=$(find "$DST_CE" "$DST_DE" \( -name cache -o -name code_cache -o -name lib \) -prune -o ! -user "$TARGET_UID_NUM" -print 2>/dev/null | head -n 20)
  if [ -n "$BAD_LINES" ]; then
    log "WARNING: Files not owned by $TARGET_UID_NAME:"
    write_all "$BAD_LINES"
  else
    log "AUDIT PASS: Files owned by $TARGET_UID_NAME (context $CE_CTX)."
  fi
}

log "=== DEBUG ${MODE} LOG: $(date '+%Y-%m-%d %H:%M:%S') ==="
log "Log file: $RUN_LOG"
log "Args: MODE=$MODE PKG=${PKG:-batch($#)} SRC=$SRC DST=$DST BACKUP_TARGET=$BACKUP_TARGET INC_EXT=$INC_EXT FIX_XML=$FIX_XML COPY_PERMS=$COPY_PERMS INC_VOLATILE=$INC_VOLATILE STOP_SRC=$STOP_SRC $RESTORE_TS"
log_file_only "--- ENV SNAPSHOT ---"
log_file_only "id: $(id 2>&1)"
log_file_only "uname: $(uname -a 2>&1)"
log_file_only "device: $(getprop ro.product.model) | Android $(getprop ro.build.version.release) (SDK $(getprop ro.build.version.sdk))"
log_file_only "selinux: $(getenforce 2>&1)"
log_file_only "PATH: $PATH"

valid_uid "$DST" || fail "SAFETY ABORT: Target must be a valid Android user ID (got '$DST')."
if [ "$MODE" != "restore" ]; then
  valid_uid "$SRC" || fail "SAFETY ABORT: Source must be a valid Android user ID (got '$SRC')."
  [ "$SRC" != "$DST" ] || fail "SAFETY ABORT: Source User $SRC and Target User $DST cannot be the same. Source is strictly read-only."
fi

USERS_OUT=$(pm list users 2>&1)
DU_OUT=$(dumpsys user 2>/dev/null)
log_file_only "--- PM LIST USERS ---"
log_file_only "$USERS_OUT"

if [ "$MODE" = "batch" ]; then
  [ $# -gt 0 ] || fail "No packages specified for batch sync."
  for p in "$@"; do
    valid_pkg "$p" || fail "Invalid package name in batch: $p"
  done
  check_user_unlocked "$SRC" "$USERS_OUT" "$DU_OUT" || fail "Source User $SRC is not running/unlocked."
  check_user_unlocked "$DST" "$USERS_OUT" "$DU_OUT" || fail "Target User $DST is not unlocked. Switch to User $DST and unlock it first."

  TOTAL=$#
  IDX=0
  OK_CNT=0
  FAIL_CNT=0
  FAILED_LIST=""

  log "Starting batch sync of $TOTAL app(s): User $SRC (RO) -> User $DST."
  for p in "$@"; do
    IDX=$((IDX + 1))
    log "=== [$IDX/$TOTAL] Syncing $p ==="
    if (
      IN_ITEM_SUBSHELL=1
      trap - EXIT INT TERM
      run_one_pkg "$p" sync ""
    ); then
      OK_CNT=$((OK_CNT + 1))
      log "=== [$IDX/$TOTAL] OK: $p ==="
    else
      FAIL_CNT=$((FAIL_CNT + 1))
      FAILED_LIST="${FAILED_LIST:+$FAILED_LIST, }$p"
      log "=== [$IDX/$TOTAL] FAILED/SKIPPED: $p ==="
    fi
  done

  log "Debug log saved: $RUN_LOG"
  if [ "$FAIL_CNT" -eq 0 ]; then
    log "Batch sync complete! $OK_CNT/$TOTAL app(s) synced cleanly to User $DST."
    echo "DONE" > "$STATUS"
  else
    log "Batch finished with errors: $OK_CNT succeeded, $FAIL_CNT failed ($FAILED_LIST)."
    echo "FAILED" > "$STATUS"
  fi
else
  run_one_pkg "$PKG" "$MODE" "$RESTORE_TS"
  log "Debug log saved: $RUN_LOG"
  if [ "$MODE" = "restore" ]; then
    log "Restore complete for $PKG in User $DST."
  elif [ "$STOP_SRC" = "1" ]; then
    log "Sync complete. Source User $SRC files were only read (the app was force-stopped there, as you chose)."
  else
    log "Sync complete! Source User $SRC was only read; you may now launch $PKG on User $DST."
  fi
  echo "DONE" > "$STATUS"
fi