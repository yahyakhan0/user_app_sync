#!/system/bin/sh
# User App Data Sync v1.2.4
export PATH="/system/bin:/system/xbin:/vendor/bin:/data/adb/ksu/bin:$PATH"
umask 077

MODE=sync
RESTORE_TS=""
BACKUP_BASE=""
PKG=""
SRC=""
DST=""
INC_OBB=1
INC_MEDIA=1
INC_APK=0
INC_CACHE=0

case "${1:-}" in
  restore)
    MODE=restore
    shift
    PKG="${1:-}"
    DST="${2:-}"
    RESTORE_TS="${3:-}"
    BACKUP_BASE="${4:-}"
    BACKUP_TARGET=0; INC_EXT=1; INC_OBB=1; INC_MEDIA=1; INC_CACHE=0; FIX_XML=1; COPY_PERMS=0; INC_VOLATILE=1; STOP_SRC=0
    ;;
  backup)
    MODE=backup
    shift
    SRC="${1:-}"
    INC_EXT="${2:-1}"
    INC_OBB="${3:-1}"
    INC_MEDIA="${4:-1}"
    INC_VOLATILE="${5:-0}"
    STOP_SRC="${6:-0}"
    BACKUP_TARGET=0; INC_CACHE=0; FIX_XML=0; COPY_PERMS=0
    case "${7:-}" in
      0|1) INC_APK="$7"; shift 7 2>/dev/null || shift $# ;;
      *) INC_APK=0; shift 6 2>/dev/null || shift $# ;;
    esac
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
    INC_OBB="${9:-1}"
    INC_MEDIA="${10:-1}"
    shift 10 2>/dev/null || shift $#
    case "${1:-}" in
      0|1) INC_CACHE="$1"; shift ;;
      *) INC_CACHE=0 ;;
    esac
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
    INC_OBB="${10:-1}"
    INC_MEDIA="${11:-1}"
    INC_CACHE="${12:-0}"
    ;;
  *)
    echo "ERROR: Invalid mode '${1:-}'. Use: sync|batch|backup|restore." >&2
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

if [ "$MODE" = "batch" ] || [ "$MODE" = "backup" ]; then
  SAFE_PKG="${MODE}"
else
  SAFE_PKG=$(echo "${PKG:-unknown}" | tr -cd 'a-zA-Z0-9._-')
  [ -z "$SAFE_PKG" ] && SAFE_PKG="unknown"
fi
if [ "$MODE" = "backup" ]; then
  SAFE_DST=$(echo "${SRC:-x}" | tr -cd '0-9')
else
  SAFE_DST=$(echo "${DST:-x}" | tr -cd '0-9')
fi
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

KEPT_EXT=""
KEPT_OBB=""
KEPT_MEDIA=""
API_LEVEL=$(getprop ro.build.version.sdk 2>/dev/null || echo 34)
case "$API_LEVEL" in ''|*[!0-9]*) API_LEVEL=34 ;; esac
TARGET_SDK=34

restore_kept() {
  if [ -n "${KEPT_EXT:-}" ] && [ -d "$KEPT_EXT" ]; then
    DST_DIR="${KEPT_EXT%.keep}"
    rm -rf "$DST_DIR"
    mv "$KEPT_EXT" "$DST_DIR" 2>/dev/null || true
    KEPT_EXT=""
  fi
  if [ -n "${KEPT_OBB:-}" ] && [ -d "$KEPT_OBB" ]; then
    DST_DIR="${KEPT_OBB%.keep}"
    rm -rf "$DST_DIR"
    mv "$KEPT_OBB" "$DST_DIR" 2>/dev/null || true
    KEPT_OBB=""
  fi
  if [ -n "${KEPT_MEDIA:-}" ] && [ -d "$KEPT_MEDIA" ]; then
    DST_DIR="${KEPT_MEDIA%.keep}"
    rm -rf "$DST_DIR"
    mv "$KEPT_MEDIA" "$DST_DIR" 2>/dev/null || true
    KEPT_MEDIA=""
  fi
}

cleanup() {
  restore_kept
  [ "${IN_ITEM_SUBSHELL:-0}" = "1" ] && return 0
  rm -rf "$WORK/sockets" "$WORK/sockets.raw" "$WORK/sync.start_ts" "$WORK"/.abx.* "$WORK"/.se_types.* "$WORK"/.sql_rw.* "$WORK"/.sql_err.* "$WORK"/.rw_hits.* "$WORK"/.rw_dbs.* "$WORK"/.rw_pb.* "$WORK"/.sync_perms.* "$WORK"/apk_stage.* "$WORK"/apk_inst.*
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
  restore_kept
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
    "/data/user/$DST/$PKG"|"/data/user/$DST/$PKG/"*|"/data/user_de/$DST/$PKG"|"/data/user_de/$DST/$PKG/"*|"/data/media/$DST/Android/data/$PKG"|"/data/media/$DST/Android/data/$PKG/"*|"/data/media/$DST/Android/obb/$PKG"|"/data/media/$DST/Android/obb/$PKG/"*|"/data/media/$DST/Android/media/$PKG"|"/data/media/$DST/Android/media/$PKG/"*)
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
    fail "Insufficient free space on /data (${FREE_KB}KB available, need >= ${NEED_KB}KB). No data was modified."
  fi
}

# Run "$2..." inside app dir $1 with the top-level entries worth keeping appended.
# Exclusions: .ota, internal lib (managed by PackageManager), .thumbnails on external media,
# and cache/code_cache unless INC_CACHE=1. Backup_*, no_backup, and app_webview are always kept
# for complete app data fidelity (Chromium locks/GPU caches are stripped on target copy only).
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
        cache|code_cache) [ "${INC_CACHE:-0}" = "1" ] || continue ;;
        .ota) continue ;;
        .thumbnails) case "$SRC_DIR" in /data/media/*) continue ;; esac ;;
        lib) case "$SRC_DIR" in /data/media/*) ;; *) continue ;; esac ;;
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
    0)
      find "$2" \( -type s -o -type p \) -delete >/dev/null 2>&1
      # Never touch $1 (source). On target copy only, strip Chromium lock/socket files,
      # WebView GPU/shader caches, and (when volatile=0) FCM appid token so cloned users
      # avoid stale locks and regenerate independent push tokens (NeoBackup/DataBackup pattern).
      case "$2" in
        /data/media/*) ;;
        *)
          if [ -d "$2/app_webview" ] && [ ! -L "$2/app_webview" ]; then
            find "$2/app_webview" \( -name 'SingletonLock' -o -name 'SingletonCookie' -o -name 'SingletonSocket' \) -prune -exec rm -rf {} + 2>/dev/null || true
            find "$2/app_webview" -type d \( -name 'GPUCache' -o -name 'ShaderCache' -o -name 'GrShaderCache' -o -name 'GraphiteDawnCache' -o -name 'DawnCache' -o -name 'DawnGraphiteCache' -o -name 'DawnWebGPUCache' \) -prune -exec rm -rf {} + 2>/dev/null || true
          fi
          if [ "${INC_VOLATILE:-0}" != "1" ]; then
            rm -f "$2/shared_prefs/com.google.android.gms.appid.xml" 2>/dev/null || true
          fi
          ;;
      esac
      return 0
      ;;
    3) return 0 ;;
    *) return 1 ;;
  esac
}

# Verify archive readability and reject absolute or parent-traversal (..) member paths.
tar_ok() {
  [ -n "$1" ] && [ -f "$1" ] || return 1
  case "$1" in
    *.gz) LIST=$(tar -tzf "$1" 2>/dev/null) || return 1 ;;
    *) LIST=$(tar -tf "$1" 2>/dev/null) || return 1 ;;
  esac
  printf '%s\n' "$LIST" | awk '
    /^\// || $0 == ".." || /^\.\.\// || /\/\.\.$/ || /\/\.\.\// { bad = 1; exit }
    END { exit bad ? 1 : 0 }
  '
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
  {
    cat "$WORK/sockets.raw"
    sed 's|^\./||' "$WORK/sockets.raw"
    if [ "${INC_VOLATILE:-0}" != "1" ]; then
      case "$2" in
        /data/media/*) ;;
        *)
          printf './shared_prefs/com.google.android.gms.appid.xml\n'
          printf 'shared_prefs/com.google.android.gms.appid.xml\n'
          ;;
      esac
    fi
  } > "$WORK/sockets"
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
  SAVED_LIB_TGT=""
  case "$2" in
    /data/media/*) ;;
    *) [ -L "$2/lib" ] && SAVED_LIB_TGT=$(readlink "$2/lib" 2>/dev/null || true) ;;
  esac
  log "Extracting into $2..."
  # Use umask 000 inside a subshell so script's umask 077 does not strip group/other
  # permission bits on Toybox tar lacking -p; root mode & ownership are enforced afterward.
  case "$1" in
    *.gz) ( umask 000 && tar -xzf "$1" -C "$2" ) || return 1 ;;
    *) ( umask 000 && tar -xf "$1" -C "$2" ) || return 1 ;;
  esac
  if [ -n "$SAVED_LIB_TGT" ]; then
    CUR_LIB_TGT=""
    [ -L "$2/lib" ] && CUR_LIB_TGT=$(readlink "$2/lib" 2>/dev/null || true)
    if [ "$CUR_LIB_TGT" != "$SAVED_LIB_TGT" ]; then
      rm -rf "$2/lib"
      ln -s "$SAVED_LIB_TGT" "$2/lib"
      log "Restored original lib symlink: $2/lib -> $SAVED_LIB_TGT"
    fi
  fi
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
      "/data/media/$SRC/Android/obb/$PKG"|"/data/media/$SRC/Android/obb/$PKG/"*) NEW="$DST_OBB${ABS#/data/media/$SRC/Android/obb/$PKG}" ;;
      "/data/media/$SRC/Android/media/$PKG"|"/data/media/$SRC/Android/media/$PKG/"*) NEW="$DST_MEDIA${ABS#/data/media/$SRC/Android/media/$PKG}" ;;
      "/data/media/$SRC") NEW="/data/media/$DST" ;;
      "/data/media/$SRC/"*) NEW="/data/media/$DST/${ABS#/data/media/$SRC/}" ;;
      "/storage/emulated/$SRC") NEW="/storage/emulated/$DST" ;;
      "/storage/emulated/$SRC/"*) NEW="/storage/emulated/$DST/${ABS#/storage/emulated/$SRC/}" ;;
      "$DST_CE"|"$DST_CE/"*|"$DST_DE"|"$DST_DE/"*|"$DST_EXT"|"$DST_EXT/"*|"$DST_OBB"|"$DST_OBB/"*|"$DST_MEDIA"|"$DST_MEDIA/"*) continue ;;
      "/data/media/$DST"|"/data/media/$DST/"*|"/storage/emulated/$DST"|"/storage/emulated/$DST/"*|/storage/self/*|/sdcard|/sdcard/*) continue ;;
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
  C=$(ls -Zd "$1" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0(:[A-Za-z0-9_,.-]+)?$' | grep -v ':unlabeled:' | head -n 1)
  echo "${C:-$CALC_CTX}"
}

own_tree() {
  assert_safe_dst_path "$1"
  _src_ref="${2:-}"
  [ -d "$1" ] && [ ! -L "$1" ] || return 0
  CTX=$(ctx_of "$1")
  ROOT_MODE=700
  [ "${TARGET_SDK:-34}" -lt 24 ] 2>/dev/null && ROOT_MODE=751
  log "Target SELinux context for $1: $CTX (mode $ROOT_MODE)"
  chown -h "$TARGET_UID_NUM:$TARGET_UID_NUM" "$1"
  chmod "$ROOT_MODE" "$1"
  [ "$SE_MODE" != "Disabled" ] && chcon -h "$CTX" "$1"
  for e in "$1"/* "$1"/.[!.]* "$1"/..?*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    case "${e##*/}" in cache|code_cache|lib) continue ;; esac
    chown -hRP "$TARGET_UID_NUM:$TARGET_UID_NUM" "$e"
    [ "$SE_MODE" != "Disabled" ] && chcon -hR "$CTX" "$e"
  done
  # Preserve any distinct per-file SELinux types from read-only $SRC (remapped to target MCS level).
  if [ "$SE_MODE" != "Disabled" ] && [ -n "$_src_ref" ] && [ -d "$_src_ref" ] && [ ! -L "$_src_ref" ]; then
    _tgt_type=$(printf '%s' "$CTX" | sed -n 's/^u:object_r:\([^:]*\):s0.*/\1/p')
    _tgt_level=$(printf '%s' "$CTX" | sed -n 's/^u:object_r:[^:]*:\(s0[^ ]*\)$/\1/p')
    _src_base_ctx=$(ls -Zd "$_src_ref" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0(:[A-Za-z0-9_,.-]+)?$' | grep -v ':unlabeled:' | head -n 1)
    _src_base_type=$(printf '%s' "$_src_base_ctx" | sed -n 's/^u:object_r:\([^:]*\):s0.*/\1/p')
    if [ -n "$_tgt_type" ] && [ -n "$_tgt_level" ]; then
      _se_diff="${WORK:-/tmp}/.se_types.$$"
      find "$_src_ref" \( -name cache -o -name code_cache -o -name lib \) -prune -o -exec ls -Zd {} + 2>/dev/null \
        | awk -v sbt="$_src_base_type" -v tt="$_tgt_type" -v sr="$_src_ref/" '
            {
              ctx = $1
              sub(/^[^[:space:]]+[[:space:]]+/, "")
              sub(/\r$/, "")
              if (ctx !~ /^u:object_r:[^:]+:s0/) next
              n = split(ctx, a, ":")
              ftype = a[3]
              if (ftype == "" || ftype == "unlabeled" || ftype == sbt || ftype == tt) next
              if (index($0, sr) == 1) {
                rel = substr($0, length(sr) + 1)
                if (rel != "") print ftype "|" rel
              }
            }
          ' > "$_se_diff" 2>/dev/null || true
      _remapped=0
      while IFS='|' read -r _ftype _rel; do
        [ -n "$_ftype" ] && [ -n "$_rel" ] || continue
        _dst_item="$1/$_rel"
        [ -e "$_dst_item" ] || [ -L "$_dst_item" ] || continue
        assert_safe_dst_path "$_dst_item"
        chcon -h "u:object_r:${_ftype}:${_tgt_level}" "$_dst_item" 2>/dev/null && _remapped=$((_remapped + 1)) || true
      done < "$_se_diff"
      rm -f "$_se_diff"
      [ "$_remapped" -gt 0 ] && log "Preserved distinct SELinux type on $_remapped item(s) in $1"
    fi
  fi
  # Ensure cache/code_cache exist and ALWAYS enforce AOSP installd cache GID, mode,
  # and SELinux context even if those directories already exist (DataBackup pattern).
  CACHE_GID="$TARGET_UID_NUM"
  CACHE_MODE=771
  LOCAL_APP_ID=$((TARGET_UID_NUM % 100000))
  if [ "${API_LEVEL:-34}" -ge 26 ] 2>/dev/null; then
    CACHE_MODE=2771
    if [ "$LOCAL_APP_ID" -ge 10000 ] 2>/dev/null && [ "$LOCAL_APP_ID" -le 19999 ] 2>/dev/null; then
      CACHE_GID=$((TARGET_UID_NUM + 10000))
    fi
  fi
  for c in cache code_cache; do
    if [ ! -e "$1/$c" ] && [ ! -L "$1/$c" ]; then
      mkdir -p "$1/$c" 2>/dev/null || continue
    fi
    if [ -d "$1/$c" ] && [ ! -L "$1/$c" ]; then
      chown -hRP "$TARGET_UID_NUM:$CACHE_GID" "$1/$c" 2>/dev/null || true
      chmod "$CACHE_MODE" "$1/$c" 2>/dev/null || true
      [ "$SE_MODE" != "Disabled" ] && chcon -hR "$CTX" "$1/$c" 2>/dev/null || true
    fi
  done
}

# Read-only SSAID capture: supports plaintext XML and Android 12+ ABX via abx2xml (never uses -i).
read_ssaid_for_user() {
  U_ID="$1"
  F="/data/system/users/$U_ID/settings_ssaid.xml"
  [ -f "$F" ] || return 0
  if head -c 5 "$F" 2>/dev/null | grep -q '<?xml'; then
    grep -F "package=\"$PKG\"" "$F" 2>/dev/null | sed -n 's/.*value="\([0-9a-fA-F]\{1,\}\)".*/\1/p' | head -n 1
  elif head -c 3 "$F" 2>/dev/null | grep -q 'ABX' && command -v abx2xml >/dev/null 2>&1; then
    TMP_ABX="$WORK/.abx.$$"
    if abx2xml "$F" "$TMP_ABX" >/dev/null 2>&1 && [ -f "$TMP_ABX" ]; then
      grep -F "package=\"$PKG\"" "$TMP_ABX" 2>/dev/null | sed -n 's/.*value="\([0-9a-fA-F]\{1,\}\)".*/\1/p' | head -n 1
    fi
    rm -f "$TMP_ABX"
  fi
}

# Capture granted/denied runtime permissions, explicit AppOps (UID vs package mode), and optional read-only SSAID.
save_user_perms() {
  U_ID="$1"
  DUMP="$2"
  OUT_FILE="$3"
  : > "$OUT_FILE"
  printf '%s\n' "$DUMP" | awk -v u="User $U_ID:" '
    $0 ~ "^[[:space:]]*" u { in_u=1; next }
    in_u && /^[[:space:]]*User [0-9]+:/ { exit }
    in_u && /runtime permissions:/ { in_p=1; next }
    in_u && in_p && /^[[:space:]]*(install permissions|gids|sharedUser|overlay|Queries|declared permissions|requested permissions):/ { in_p=0; next }
    in_u && in_p && /^[[:space:]]*[A-Za-z0-9_.-]+:/ && /granted=(true|false)/ {
      gsub(/^[[:space:]]+/, ""); split($1, a, ":");
      if ($0 ~ /granted=true/) print "PERM|" a[1];
      else if ($0 ~ /granted=false/) print "PERM_DENY|" a[1];
    }
  ' >> "$OUT_FILE"
  appops get --user "$U_ID" "$PKG" 2>/dev/null | tr -d '\r' | awk '
    {
      raw = $0
      sub(/^[[:space:]]+/, "")
    }
    /^No operations/ { in_uid = 0; next }
    /^Uid mode:/ {
      sub(/^Uid mode:[[:space:]]*/, "")
      if ($0 == "") { in_uid = 1; next }
      in_uid = 0
      if ($0 ~ /^[A-Z0-9_]+:[[:space:]]*(allow|ignore|deny|foreground|errored)/) {
        op = $1; sub(/:$/, "", op)
        mode = $2; sub(/[;,].*$/, "", mode)
        if (op != "" && mode ~ /^(allow|ignore|deny|foreground|errored)$/) print "APPOP_UID|" op "|" mode
      }
      next
    }
    /^[A-Z0-9_]+:[[:space:]]*(allow|ignore|deny|foreground|errored)/ {
      op = $1; sub(/:$/, "", op)
      mode = $2; sub(/[;,].*$/, "", mode)
      if (op != "" && mode ~ /^(allow|ignore|deny|foreground|errored)$/) {
        if (in_uid && raw ~ /^[[:space:]]+/) print "APPOP_UID|" op "|" mode
        else print "APPOP|" op "|" mode
      }
      next
    }
    { in_uid = 0 }
  ' >> "$OUT_FILE"
  CAP_SSAID=$(read_ssaid_for_user "$U_ID")
  [ -n "$CAP_SSAID" ] && echo "SSAID|$CAP_SSAID" >> "$OUT_FILE"
  [ -s "$OUT_FILE" ] || rm -f "$OUT_FILE"
}

restore_saved_perms() {
  PF="$1"
  [ -f "$PF" ] || return 0
  RESTORED_PERMS=0
  REVOKED_PERMS=0
  RESTORED_OPS=0
  while IFS='|' read -r kind val extra; do
    case "$kind" in
      PERM)
        pm grant --user "$DST" "$PKG" "$val" >/dev/null 2>&1 && RESTORED_PERMS=$((RESTORED_PERMS + 1))
        ;;
      PERM_DENY)
        pm revoke --user "$DST" "$PKG" "$val" >/dev/null 2>&1 && REVOKED_PERMS=$((REVOKED_PERMS + 1))
        ;;
      APPOP_UID)
        OP_MODE="${extra:-allow}"
        case "$OP_MODE" in
          allow|ignore|deny|foreground|errored)
            if appops set --user "$DST" --uid "$PKG" "$val" "$OP_MODE" >/dev/null 2>&1; then
              RESTORED_OPS=$((RESTORED_OPS + 1))
            elif appops set --user "$DST" "$PKG" "$val" "$OP_MODE" >/dev/null 2>&1; then
              RESTORED_OPS=$((RESTORED_OPS + 1))
            fi
            ;;
        esac
        ;;
      APPOP)
        OP_MODE="${extra:-allow}"
        case "$OP_MODE" in
          allow|ignore|deny|foreground|errored)
            appops set --user "$DST" "$PKG" "$val" "$OP_MODE" >/dev/null 2>&1 && RESTORED_OPS=$((RESTORED_OPS + 1))
            ;;
        esac
        ;;
      SSAID)
        log "NOTE: Saved SSAID (reference only, not modified): $val"
        ;;
    esac
  done < "$PF"
  log "Restored $RESTORED_PERMS granted perm(s), $REVOKED_PERMS revoked perm(s), $RESTORED_OPS AppOp(s)."
}

_probe_media_dir() {
  _pm_parent="$1"
  _pm_skip="$2"
  _pm_g=""
  _pm_ctx=""
  _pm_pctx=""
  [ -d "$_pm_parent" ] && [ ! -L "$_pm_parent" ] || return 1
  _pm_pctx=$(ls -Zd "$_pm_parent" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0(:[A-Za-z0-9_,.-]+)?$' | grep -vE ':(unlabeled|storage_file|fuse|sdcardfs):' | head -n 1)
  _pm_n=0
  for _sib in "$_pm_parent"/*; do
    [ -d "$_sib" ] && [ ! -L "$_sib" ] && [ "$_sib" != "$_pm_skip" ] || continue
    case "${_sib##*/}" in *.keep) continue ;; esac
    if [ -z "$_pm_g" ]; then
      _sg=$(stat -c '%g' "$_sib" 2>/dev/null | tr -d ' \r\n')
      case "$_sg" in
        ''|0|*[!0-9]*) ;;
        *) _pm_g="$_sg" ;;
      esac
    fi
    if [ -z "$_pm_ctx" ]; then
      _sc=$(ls -Zd "$_sib" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0(:[A-Za-z0-9_,.-]+)?$' | grep -vE ':(unlabeled|storage_file|fuse|sdcardfs):' | head -n 1)
      if [ -n "$_sc" ]; then
        case "$_sc" in
          *:s0:c*,c*,c*,c*)
            [ -n "$_pm_pctx" ] && _pm_ctx="$_pm_pctx" || _pm_ctx=$(printf '%s' "$_sc" | sed 's/:s0:.*/:s0/')
            ;;
          *) _pm_ctx="$_sc" ;;
        esac
      fi
    fi
    _pm_n=$((_pm_n + 1))
    [ -n "$_pm_g" ] && [ -n "$_pm_ctx" ] && break
    [ "$_pm_n" -ge 10 ] && break
  done
  if [ -z "$_pm_g" ]; then
    _pg=$(stat -c '%g' "$_pm_parent" 2>/dev/null | tr -d ' \r\n')
    case "$_pg" in
      ''|0|*[!0-9]*) ;;
      *) _pm_g="$_pg" ;;
    esac
  fi
  [ -n "$_pm_ctx" ] || _pm_ctx="$_pm_pctx"
  [ -n "$_pm_g" ] || [ -n "$_pm_ctx" ]
}

_remap_borrowed_media_ctx() {
  _rb_ctx="$1"
  [ -n "$_rb_ctx" ] || return 0
  case "$_rb_ctx" in
    *:s0:c*)
      _rb_type=$(printf '%s' "$_rb_ctx" | sed -n 's/^u:object_r:\([^:]*\):s0.*/\1/p')
      if [ -n "$_rb_type" ] && valid_uid "${DST:-}"; then
        printf 'u:object_r:%s:s0:c%s,c%s\n' "$_rb_type" "$((512 + DST % 256))" "$((768 + DST / 256 % 256))"
      else
        printf '%s\n' "$_rb_ctx" | sed 's/:s0:.*/:s0/'
      fi
      ;;
    *) printf '%s\n' "$_rb_ctx" ;;
  esac
}

apply_media_attrs() {
  DIR="$1"
  PARENT="$2"
  DEF_GID="$3"
  LABEL="$4"
  [ -d "$DIR" ] || return 0
  assert_safe_dst_path "$DIR"
  G=""
  M_CTX=""
  if _probe_media_dir "$PARENT" "$DIR"; then
    G="$_pm_g"
    M_CTX="$_pm_ctx"
  fi
  # If target user has no siblings and parent context is invalid (e.g. fresh secondary user),
  # probe $SRC first and then any other existing user read-only before falling back to restorecon.
  if [ -z "$M_CTX" ] || [ -z "$G" ]; then
    _sub="${PARENT##*/}"
    _u_base="${PARENT%/Android/*}"
    _media_root="${_u_base%/*}"
    if [ "$_media_root" != "$PARENT" ] && [ -d "$_media_root" ]; then
      _fb_users=""
      [ -n "${SRC:-}" ] && [ "$SRC" != "${DST:-}" ] && _fb_users="$SRC"
      for _ud in "$_media_root"/[0-9]*; do
        [ -d "$_ud" ] && [ ! -L "$_ud" ] || continue
        _ou="${_ud##*/}"
        [ "$_ou" = "${DST:-}" ] && continue
        [ "$_ou" = "${SRC:-}" ] && continue
        _fb_users="${_fb_users:+$_fb_users }$_ou"
      done
      for _ou in $_fb_users; do
        _op="$_media_root/$_ou/Android/$_sub"
        _probe_media_dir "$_op" "" || continue
        [ -z "$G" ] && [ -n "$_pm_g" ] && G="$_pm_g"
        if [ -z "$M_CTX" ] && [ -n "$_pm_ctx" ]; then
          M_CTX=$(_remap_borrowed_media_ctx "$_pm_ctx")
          log "Fallback $LABEL SELinux context from User $_ou (read-only), remapped for User $DST: $M_CTX"
        fi
        [ -n "$G" ] && [ -n "$M_CTX" ] && break
      done
    fi
  fi
  [ -n "$G" ] || G="$DEF_GID"
  log "Detected $LABEL GID=$G${M_CTX:+ CTX=$M_CTX}"
  chown -hRP "$TARGET_UID_NUM:$G" "$DIR"
  find "$DIR" -type d -exec chmod 2770 {} +
  find "$DIR" -type f -exec chmod 660 {} +
  if [ "$SE_MODE" != "Disabled" ]; then
    if [ -n "$M_CTX" ]; then
      if chcon -hR "$M_CTX" "$DIR" 2>/dev/null; then
        log "Applied $LABEL SELinux context via chcon -hR: $M_CTX"
      else
        run_logged "restorecon $LABEL (chcon fallback)" restorecon -RF "$DIR" || true
      fi
    else
      log "No valid $LABEL SELinux context found on target/source/other users; falling back to restorecon."
      run_logged "restorecon $LABEL" restorecon -RF "$DIR" || true
    fi
  fi
}

finish_tree_attrs() {
  DO_EXT="${1:-0}"
  DO_OBB="${2:-0}"
  DO_MEDIA="${3:-0}"
  DO_PRESERVE_TYPES="${4:-0}"
  fix_links "$DST_CE"
  fix_links "$DST_DE"
  fix_links "$DST_EXT"
  fix_links "$DST_OBB"
  fix_links "$DST_MEDIA"
  if [ "$DO_PRESERVE_TYPES" = "1" ]; then
    own_tree "$DST_CE" "${SRC_CE:-}"
    own_tree "$DST_DE" "${SRC_DE:-}"
  else
    own_tree "$DST_CE"
    own_tree "$DST_DE"
  fi
  [ "$DO_EXT" = "1" ] && apply_media_attrs "$DST_EXT" "/data/media/$DST/Android/data" "ext_data_rw" "Android/data"
  [ "$DO_OBB" = "1" ] && apply_media_attrs "$DST_OBB" "/data/media/$DST/Android/obb" "ext_obb_rw" "Android/obb"
  [ "$DO_MEDIA" = "1" ] && apply_media_attrs "$DST_MEDIA" "/data/media/$DST/Android/media" "media_rw" "Android/media"
}

rollback_prewipe() {
  RB_PREFIX="$1"
  [ -f "${RB_PREFIX}.set" ] || return 1
  log "ATTEMPTING ROLLBACK to pre-wipe backup ($RB_PREFIX)..."
  am force-stop --user "$DST" "$PKG" >/dev/null 2>&1 || true
  wipe_dir "$DST_CE"
  wipe_dir "$DST_DE"
  wipe_dir "$DST_EXT"
  wipe_dir "$DST_OBB"
  wipe_dir "$DST_MEDIA"
  restore_tree "$(part_file "$RB_PREFIX" ce)" "$DST_CE" || return 1
  restore_tree "$(part_file "$RB_PREFIX" de)" "$DST_DE" || return 1
  restore_tree "$(part_file "$RB_PREFIX" ext)" "$DST_EXT" || return 1
  restore_tree "$(part_file "$RB_PREFIX" obb)" "$DST_OBB" || return 1
  restore_tree "$(part_file "$RB_PREFIX" media)" "$DST_MEDIA" || return 1
  RB_EXT=0; [ -z "$(part_file "$RB_PREFIX" ext)" ] || RB_EXT=1
  RB_OBB=0; [ -z "$(part_file "$RB_PREFIX" obb)" ] || RB_OBB=1
  RB_MEDIA=0; [ -z "$(part_file "$RB_PREFIX" media)" ] || RB_MEDIA=1
  finish_tree_attrs "$RB_EXT" "$RB_OBB" "$RB_MEDIA"
  restore_saved_perms "${RB_PREFIX}.perms"
  log "ROLLED BACK User $DST cleanly to pre-wipe backup."
  return 0
}

# $1 = copy (straight from Source User $SRC) | restore (backup set $2); $3 = rollback prefix
apply_data() {
  HOW="$1"
  SET_PREFIX="$2"
  RB_PREFIX="${3:-}"

  assert_safe_dst_path "$DST_CE"
  assert_safe_dst_path "$DST_DE"
  assert_safe_dst_path "$DST_EXT"
  assert_safe_dst_path "$DST_OBB"
  assert_safe_dst_path "$DST_MEDIA"

  for d in "$DST_CE" "$DST_DE" "$DST_EXT" "$DST_OBB" "$DST_MEDIA"; do
    [ ! -L "$d" ] || fail "SAFETY ABORT: $d is a symlink."
  done

  # Set aside excluded external folders so pm clear cannot delete them.
  if [ "$INC_EXT" != "1" ] && [ -d "$DST_EXT" ]; then
    mv "$DST_EXT" "$DST_EXT.keep" || fail "Could not set aside Android/data. User $DST was not touched."
    KEPT_EXT="$DST_EXT.keep"
  fi
  if [ "$INC_OBB" != "1" ] && [ -d "$DST_OBB" ]; then
    mv "$DST_OBB" "$DST_OBB.keep" || fail "Could not set aside Android/obb. User $DST was not touched."
    KEPT_OBB="$DST_OBB.keep"
  fi
  if [ "$INC_MEDIA" != "1" ] && [ -d "$DST_MEDIA" ]; then
    mv "$DST_MEDIA" "$DST_MEDIA.keep" || fail "Could not set aside Android/media. User $DST was not touched."
    KEPT_MEDIA="$DST_MEDIA.keep"
  fi
  run_logged "pm clear user $DST" pm clear --user "$DST" "$PKG"
  CLEAR_RC=$?
  restore_kept
  [ "$CLEAR_RC" -eq 0 ] || fail "pm clear failed."
  if [ -d "$DST_CE" ] && [ ! -L "$DST_CE" ]; then
    REAL_UID=$(stat -c '%u' "$DST_CE" 2>/dev/null | tr -d ' \r\n')
    case "$REAL_UID" in
      ''|*[!0-9]*) ;;
      *)
        if [ "$REAL_UID" -ge 10000 ] 2>/dev/null; then
          if [ "$REAL_UID" != "$TARGET_UID_NUM" ]; then
            log "Updated Target UID from installd ($DST_CE): $TARGET_UID_NUM -> $REAL_UID"
          fi
          TARGET_UID_NUM="$REAL_UID"
        fi
        ;;
    esac
    REAL_CTX=$(ls -Zd "$DST_CE" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0(:[A-Za-z0-9_,.-]+)?$' | grep -v ':unlabeled:' | head -n 1)
    if [ -n "$REAL_CTX" ]; then
      if [ "$REAL_CTX" != "$CALC_CTX" ]; then
        log "Updated Target SELinux context from installd ($DST_CE): $CALC_CTX -> $REAL_CTX"
      fi
      CALC_CTX="$REAL_CTX"
    fi
  fi
  wipe_dir "$DST_CE"
  wipe_dir "$DST_DE"
  [ "$INC_EXT" != "1" ] || wipe_dir "$DST_EXT"
  [ "$INC_OBB" != "1" ] || wipe_dir "$DST_OBB"
  [ "$INC_MEDIA" != "1" ] || wipe_dir "$DST_MEDIA"

  OK=1
  HAS_EXT=0
  HAS_OBB=0
  HAS_MEDIA=0
  if [ "$HOW" = "copy" ]; then
    copy_tree "$SRC_CE" "$DST_CE" && copy_tree "$SRC_DE" "$DST_DE" || OK=0
    if [ "$OK" = "1" ] && [ "$INC_EXT" = "1" ]; then
      copy_tree "$SRC_EXT" "$DST_EXT" || OK=0
      HAS_EXT=1
    fi
    if [ "$OK" = "1" ] && [ "$INC_OBB" = "1" ]; then
      copy_tree "$SRC_OBB" "$DST_OBB" || OK=0
      HAS_OBB=1
    fi
    if [ "$OK" = "1" ] && [ "$INC_MEDIA" = "1" ]; then
      copy_tree "$SRC_MEDIA" "$DST_MEDIA" || OK=0
      HAS_MEDIA=1
    fi
  else
    A_EXT=$(part_file "$SET_PREFIX" ext)
    A_OBB=$(part_file "$SET_PREFIX" obb)
    A_MEDIA=$(part_file "$SET_PREFIX" media)
    restore_tree "$(part_file "$SET_PREFIX" ce)" "$DST_CE" \
      && restore_tree "$(part_file "$SET_PREFIX" de)" "$DST_DE" \
      && restore_tree "$A_EXT" "$DST_EXT" \
      && restore_tree "$A_OBB" "$DST_OBB" \
      && restore_tree "$A_MEDIA" "$DST_MEDIA" || OK=0
    [ -z "$A_EXT" ] || HAS_EXT=1
    [ -z "$A_OBB" ] || HAS_OBB=1
    [ -z "$A_MEDIA" ] || HAS_MEDIA=1
  fi

  if [ "$OK" != "1" ]; then
    if [ -n "$RB_PREFIX" ] && rollback_prewipe "$RB_PREFIX"; then
      fail "Copy failed; rolled back User $DST to pre-wipe backup."
    fi
    fail "Copy into User $DST failed."
  fi

  PRESERVE_SE=0
  [ "$HOW" = "copy" ] && PRESERVE_SE=1
  finish_tree_attrs "$HAS_EXT" "$HAS_OBB" "$HAS_MEDIA" "$PRESERVE_SE"
}

MOD_DIR=$(CDPATH= cd -- "${0%/*}/.." 2>/dev/null && pwd || echo "")
SQLITE3_BIN=""

run_sqlite3() {
  _s3_bin="$1"
  shift
  case "$_s3_bin" in
    /data/data/com.termux/files/usr/bin/sqlite3)
      LD_LIBRARY_PATH="/data/data/com.termux/files/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$_s3_bin" "$@"
      ;;
    *)
      "$_s3_bin" "$@"
      ;;
  esac
}

find_sqlite3() {
  if [ -n "${SQLITE3_BIN:-}" ] && [ -x "$SQLITE3_BIN" ]; then
    printf '%s\n' "$SQLITE3_BIN"
    return 0
  fi
  _s3=$(command -v sqlite3 2>/dev/null || true)
  if [ -n "$_s3" ] && [ -x "$_s3" ] && run_sqlite3 "$_s3" --version >/dev/null 2>&1; then
    SQLITE3_BIN="$_s3"
    printf '%s\n' "$SQLITE3_BIN"
    return 0
  fi
  _raw_arch=$(uname -m 2>/dev/null || getprop ro.product.cpu.abi 2>/dev/null || echo "")
  _arch_dir=""
  case "$_raw_arch" in
    aarch64|arm64|arm64-v8a) _arch_dir="arm64-v8a" ;;
    armv7*|armv8l|arm|armeabi-v7a) _arch_dir="armeabi-v7a" ;;
    x86_64) _arch_dir="x86_64" ;;
    i?86|x86) _arch_dir="x86" ;;
  esac
  for _cand in \
    "${_arch_dir:+${MOD_DIR:-}/bin/${_arch_dir}/sqlite3}" \
    "${MOD_DIR:-}/bin/sqlite3" \
    "${_arch_dir:+/data/adb/modules/user_app_sync/bin/${_arch_dir}/sqlite3}" \
    /data/adb/modules/user_app_sync/bin/sqlite3 \
    /data/data/com.termux/files/usr/bin/sqlite3 \
    /system/bin/sqlite3 \
    /system/xbin/sqlite3 \
    /vendor/bin/sqlite3 \
    /data/adb/ksu/bin/sqlite3 \
    /data/adb/magisk/sqlite3 \
    /data/adb/ap/bin/sqlite3; do
    [ -n "$_cand" ] && [ -f "$_cand" ] && [ -x "$_cand" ] || continue
    if run_sqlite3 "$_cand" --version >/dev/null 2>&1; then
      SQLITE3_BIN="$_cand"
      printf '%s\n' "$SQLITE3_BIN"
      return 0
    fi
  done
  return 1
}

is_sqlite_file() {
  _sf="$1"
  [ -f "$_sf" ] && [ ! -L "$_sf" ] || return 1
  case "$_sf" in
    *-wal|*-shm|*-journal) return 1 ;;
  esac
  _sf_hdr=$(head -c 15 "$_sf" 2>/dev/null)
  [ "$_sf_hdr" = "SQLite format 3" ]
}

# NUL-safe pattern match for binary files (SQLite DBs, WAL sidecars, protobuf datastores).
# Android Toybox grep stops at the first NUL byte on binary input; converting \0 to \n avoids false negatives.
binary_grep_match() {
  _bg_re="$1"
  shift
  for _bg_f in "$@"; do
    [ -f "$_bg_f" ] && [ ! -L "$_bg_f" ] || continue
    if tr '\000' '\n' < "$_bg_f" 2>/dev/null | LC_ALL=C grep -qE "$_bg_re" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

is_binary_file() {
  _bf="$1"
  _bsz=$(stat -c '%s' "$_bf" 2>/dev/null || wc -c < "$_bf" 2>/dev/null | tr -d ' \t\r\n')
  case "$_bsz" in ''|*[!0-9]*) return 0 ;; esac
  [ "$_bsz" -gt 10485760 ] && return 0
  [ "$_bsz" -eq 0 ] && return 1
  _bclean=$(tr -d '\000' < "$_bf" 2>/dev/null | wc -c | tr -d ' \t\r\n')
  [ "$_bclean" != "$_bsz" ]
}

# Safely update TEXT columns containing $SRC paths inside a target-copy SQLite DB.
# Never modifies $SRC (assert_safe_dst_path enforced) and never runs raw sed on DB files.
rewrite_sqlite_db() {
  _db="$1"
  _fallback_ctx="$2"
  _db_grep_re="$3"
  is_sqlite_file "$_db" || return 0
  assert_safe_dst_path "$_db"

  if ! binary_grep_match "$_db_grep_re" "$_db" "${_db}-wal" "${_db}-journal"; then
    return 0
  fi

  _sqlite3=$(find_sqlite3) || {
    log "WARNING: sqlite3 not available (checked PATH, module bin, Termux, root bins); DB contains User $SRC path strings (raw sed skipped): $_db"
    return 0
  }

  _o_uid=$(stat -c '%u' "$_db" 2>/dev/null)
  _o_gid=$(stat -c '%g' "$_db" 2>/dev/null)
  _o_mode=$(stat -c '%a' "$_db" 2>/dev/null)
  _o_ctx=$(ls -Zd "$_db" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0(:[A-Za-z0-9_,.-]+)?$' | grep -v ':unlabeled:' | head -n 1)

  _sql_err="${WORK:-/tmp}/.sql_err.$$"

  # Checkpoint any unmerged WAL on the target copy first.
  if ! run_sqlite3 "$_sqlite3" -batch -noheader -init /dev/null "$_db" "PRAGMA busy_timeout=3000; PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null 2>"$_sql_err"; then
    log_file_only "WARNING: wal_checkpoint(TRUNCATE) failed on ${_db##*/}: $(cat "$_sql_err" 2>/dev/null)"
  fi

  # Classify tables as V (virtual) or T (regular) so virtual tables and FTS/RTree shadow tables are skipped.
  _schema=$(run_sqlite3 "$_sqlite3" -batch -noheader -init /dev/null "$_db" "SELECT name || '|' || (CASE WHEN lower(ltrim(replace(replace(COALESCE(sql,''), char(10), ' '), char(9), ' '))) LIKE 'create virtual table%' THEN 'V' ELSE 'T' END) FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%';" 2>"$_sql_err") || {
    log "WARNING: sqlite3 could not read schema (raw sed skipped) for ${_db##*/}: $(cat "$_sql_err" 2>/dev/null)"
    rm -f "$_sql_err"
    return 0
  }
  if [ -s "$_sql_err" ]; then
    log_file_only "WARNING: sqlite3 schema query stderr on ${_db##*/}: $(cat "$_sql_err" 2>/dev/null)"
  fi
  rm -f "$_sql_err"

  _vtabs=$(printf '%s\n' "$_schema" | awk -F'|' '$2 == "V" && $1 != "" { print $1 }')
  _tables=$(printf '%s\n' "$_schema" | awk -F'|' '$2 == "T" && $1 != "" { print $1 }')

  _all_pairs="/mnt/user/$SRC/emulated/$SRC|/mnt/user/$DST/emulated/$DST
/mnt/pass_through/$SRC/emulated/$SRC|/mnt/pass_through/$DST/emulated/$DST
/data/user/$SRC/$PKG|/data/user/$DST/$PKG
/data/user_de/$SRC/$PKG|/data/user_de/$DST/$PKG
/data/media/$SRC|/data/media/$DST
/storage/emulated/$SRC|/storage/emulated/$DST"
  if [ "$SRC" = "0" ]; then
    _all_pairs="$_all_pairs
/data/data/$PKG|/data/user/$DST/$PKG"
  fi

  # Pre-filter to only pairs actually present in the DB/WAL/journal (cuts SQL size & table scans sharply).
  _pairs=""
  while IFS='|' read -r _sp _sr; do
    [ -n "$_sp" ] || continue
    _p_re=$(printf '%s' "$_sp" | sed 's/\./\\./g')
    _jp_re=$(printf '%s' "$_p_re" | sed 's|/|\\\\/|g')
    if binary_grep_match "(${_p_re}|${_jp_re})" "$_db" "${_db}-wal" "${_db}-journal"; then
      _pairs="${_pairs}${_sp}|${_sr}
"
    fi
  done <<PEOF
$_all_pairs
PEOF

  if [ -z "$_pairs" ]; then
    log_file_only "NOTE: ${_db##*/} matched broad pattern but no specific User $SRC pair after checkpoint."
    return 0
  fi

  _sql_file="${WORK:-/tmp}/.sql_rw.$$"
  {
    printf '.bail off\n'
    printf '.headers off\n'
    printf '.mode list\n'
    printf 'PRAGMA busy_timeout=3000;\n'
    printf 'PRAGMA foreign_keys=OFF;\n'
    printf '%s\n' "$_tables" | while IFS= read -r _tbl; do
      [ -n "$_tbl" ] || continue
      # Skip shadow tables belonging to any virtual table (FTS3/4/5, RTree).
      _is_shadow=0
      if [ -n "$_vtabs" ]; then
        while IFS= read -r _vt; do
          [ -n "$_vt" ] || continue
          case "$_tbl" in
            "${_vt}_content"|"${_vt}_segments"|"${_vt}_segdir"|"${_vt}_docsize"|"${_vt}_stat"|"${_vt}_data"|"${_vt}_idx"|"${_vt}_config"|"${_vt}_node"|"${_vt}_parent"|"${_vt}_rowid")
              _is_shadow=1
              break
              ;;
          esac
        done <<VEOF
$_vtabs
VEOF
      fi
      if [ "$_is_shadow" -eq 1 ]; then
        log_file_only "SKIP virtual shadow table '$_tbl' in ${_db##*/}"
        continue
      fi
      _qtbl=$(printf '%s' "$_tbl" | sed 's/"/""/g')
      _cols=$(run_sqlite3 "$_sqlite3" -batch -noheader -init /dev/null "$_db" "PRAGMA table_info(\"$_qtbl\");" 2>/dev/null | awk -F'|' '
        {
          t = toupper($3)
          if (t == "" || t ~ /(TEXT|CHAR|CLOB)/) print $2
        }
      ')
      [ -n "$_cols" ] || continue
      printf 'BEGIN;\n'
      printf '%s\n' "$_cols" | while IFS= read -r _col; do
        [ -n "$_col" ] || continue
        _qcol=$(printf '%s' "$_col" | sed 's/"/""/g')
        # Emit flat, linear per-form UPDATE statements to avoid exponential CASE expansion,
        # /system/bin/printf E2BIG on Android mksh, and false prefix hits in total_changes().
        while IFS='|' read -r _sp _sr; do
          [ -n "$_sp" ] || continue
          _jsp=$(printf '%s' "$_sp" | sed 's|/|\\/|g')
          _jsr=$(printf '%s' "$_sr" | sed 's|/|\\/|g')
          # Exact whole-column matches (including file:// URIs) in a single flat value-switched CASE
          cat <<SQLEOF
UPDATE "${_qtbl}" SET "${_qcol}" = CASE "${_qcol}" WHEN '${_sp}' THEN '${_sr}' WHEN '${_jsp}' THEN '${_jsr}' WHEN 'file://${_sp}' THEN 'file://${_sr}' WHEN 'file:\/\/${_jsp}' THEN 'file:\/\/${_jsr}' ELSE "${_qcol}" END WHERE typeof("${_qcol}") = 'text' AND "${_qcol}" IN ('${_sp}','${_jsp}','file://${_sp}','file:\/\/${_jsp}');
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_sp}/', '${_sr}/') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_sp}/') > 0;
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_jsp}\\/', '${_jsr}\\/') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_jsp}\\/') > 0;
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_jsp}\\"', '${_jsr}\\"') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_jsp}\\"') > 0;
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_sp} ', '${_sr} ') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_sp} ') > 0;
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_jsp} ', '${_jsr} ') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_jsp} ') > 0;
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_sp}''', '${_sr}''') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_sp}''') > 0;
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_jsp}''', '${_jsr}''') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_jsp}''') > 0;
SQLEOF
          for _d in '"' '<' '&' ',' ';' ')' ']' '}' '?' '#'; do
            cat <<SQLEOF
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_sp}${_d}', '${_sr}${_d}') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_sp}${_d}') > 0;
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_jsp}${_d}', '${_jsr}${_d}') WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_jsp}${_d}') > 0;
SQLEOF
          done
          for _cc in 10 13 9; do
            cat <<SQLEOF
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_sp}' || char(${_cc}), '${_sr}' || char(${_cc})) WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_sp}' || char(${_cc})) > 0;
UPDATE "${_qtbl}" SET "${_qcol}" = replace("${_qcol}", '${_jsp}' || char(${_cc}), '${_jsr}' || char(${_cc})) WHERE typeof("${_qcol}") = 'text' AND instr("${_qcol}", '${_jsp}' || char(${_cc})) > 0;
SQLEOF
          done
        done <<SQLEOF
$_pairs
SQLEOF
      done
      printf 'COMMIT;\n'
    done
    printf "SELECT '__UAS_CHANGED__|' || total_changes();\n"
  } > "$_sql_file"

  if [ -n "$_vtabs" ]; then
    log_file_only "SKIP virtual table(s) in ${_db##*/}: $(printf '%s' "$_vtabs" | tr '\n' ' ')"
  fi

  _sql_err="${WORK:-/tmp}/.sql_err.$$"
  _sql_out=$(run_sqlite3 "$_sqlite3" -batch -noheader -init /dev/null "$_db" < "$_sql_file" 2>"$_sql_err")
  _sql_rc=$?
  rm -f "$_sql_file"
  if [ -s "$_sql_err" ]; then
    log "WARNING: sqlite3 error(s) while updating ${_db##*/}:"
    while IFS= read -r _el; do
      log "  | $_el"
    done < "$_sql_err"
  elif [ "$_sql_rc" -ne 0 ]; then
    log "WARNING: sqlite3 exited with RC=$_sql_rc while updating ${_db##*/}"
  fi
  rm -f "$_sql_err"

  _changed=$(printf '%s\n' "$_sql_out" | tr -d '\r' | sed -n 's/^__UAS_CHANGED__|\([0-9][0-9]*\)$/\1/p' | tail -n 1)

  _sql_err="${WORK:-/tmp}/.sql_err.$$"
  if ! run_sqlite3 "$_sqlite3" -batch -noheader -init /dev/null "$_db" "PRAGMA busy_timeout=3000; PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null 2>"$_sql_err"; then
    log_file_only "WARNING: post-update wal_checkpoint(TRUNCATE) failed on ${_db##*/}: $(cat "$_sql_err" 2>/dev/null)"
  fi
  rm -f "$_sql_err"

  # Restore ownership, mode, and SELinux context on DB and any WAL/SHM sidecars.
  for _df in "$_db" "${_db}-wal" "${_db}-shm"; do
    [ -e "$_df" ] && [ ! -L "$_df" ] || continue
    [ -n "$_o_uid" ] && [ -n "$_o_gid" ] && chown -h "$_o_uid:$_o_gid" "$_df" 2>/dev/null || chown -h "$TARGET_UID_NUM:$TARGET_UID_NUM" "$_df" 2>/dev/null || true
    [ -n "$_o_mode" ] && chmod "$_o_mode" "$_df" 2>/dev/null || true
    if [ "$SE_MODE" != "Disabled" ]; then
      if [ -n "$_o_ctx" ]; then
        chcon -h "$_o_ctx" "$_df" 2>/dev/null || true
      elif [ -n "$_fallback_ctx" ]; then
        chcon -h "$_fallback_ctx" "$_df" 2>/dev/null || true
      fi
    fi
  done

  case "$_changed" in
    ''|0|*[!0-9]*)
      log_file_only "NOTE: ${_db##*/} contained User $SRC path strings (e.g. BLOB/freelist/virtual table); 0 TEXT rows updated."
      ;;
    *)
      DB_PATCHED=$((DB_PATCHED + 1))
      log "Updated $_changed row(s) in SQLite DB ${_db##*/}"
      ;;
  esac
}

rewrite_paths() {
  _root="$1"
  [ -d "$_root" ] && [ ! -L "$_root" ] || return 0
  assert_safe_dst_path "$_root"
  CTX=$(ctx_of "$_root")
  ESC_PKG=$(printf '%s' "$PKG" | sed 's/\./\\./g')

  # Boundary character class for POSIX BRE (sed) and ERE (grep -E): ']' must come first.
  B='[]"'\''<>&,;)?#}[:space:]]'
  SLASH_OPT="(/|\\\\/|${B}|\$)"

  # Build fast ERE pre-filter for text files (with boundaries) and SQLite DBs (raw substring).
  _base_re="/mnt/user/${SRC}/emulated/${SRC}|\\\\/mnt\\\\/user\\\\/${SRC}\\\\/emulated\\\\/${SRC}|/mnt/pass_through/${SRC}/emulated/${SRC}|\\\\/mnt\\\\/pass_through\\\\/${SRC}\\\\/emulated\\\\/${SRC}|/data/user/${SRC}/${ESC_PKG}|\\\\/data\\\\/user\\\\/${SRC}\\\\/${ESC_PKG}|/data/user_de/${SRC}/${ESC_PKG}|\\\\/data\\\\/user_de\\\\/${SRC}\\\\/${ESC_PKG}|/data/media/${SRC}|\\\\/data\\\\/media\\\\/${SRC}|/storage/emulated/${SRC}|\\\\/storage\\\\/emulated\\\\/${SRC}"
  if [ "$SRC" = "0" ]; then
    _base_re="${_base_re}|/data/data/${ESC_PKG}|\\\\/data\\\\/data\\\\/${ESC_PKG}"
  fi
  GREP_RE="(${_base_re})${SLASH_OPT}"
  DB_GREP_RE="(${_base_re})"

  # Build sed script once covering unescaped and JSON-escaped (\/) variants.
  # file:// and file:\/\/\/ URIs are handled naturally because they contain the matched paths.
  SED_EXPR=""
  _add_rule() {
    _p_re="$1"
    _r_lit="$2"
    _jp_re=$(printf '%s' "$_p_re" | sed 's|/|\\\\/|g')
    _jr_lit=$(printf '%s' "$_r_lit" | sed 's|/|\\\\/|g')
    SED_EXPR="${SED_EXPR:+$SED_EXPR; }s|${_p_re}/|${_r_lit}/|g; s|${_p_re}\\(${B}\\)|${_r_lit}\\1|g; s|${_p_re}$|${_r_lit}|g"
    SED_EXPR="${SED_EXPR}; s|${_jp_re}\\\\/|${_jr_lit}\\\\/|g; s|${_jp_re}\\\\\"|${_jr_lit}\\\\\"|g; s|${_jp_re}\\(${B}\\)|${_jr_lit}\\1|g; s|${_jp_re}$|${_jr_lit}|g"
  }
  _add_rule "/mnt/user/${SRC}/emulated/${SRC}" "/mnt/user/${DST}/emulated/${DST}"
  _add_rule "/mnt/pass_through/${SRC}/emulated/${SRC}" "/mnt/pass_through/${DST}/emulated/${DST}"
  _add_rule "/data/user/${SRC}/${ESC_PKG}" "/data/user/${DST}/${PKG}"
  _add_rule "/data/user_de/${SRC}/${ESC_PKG}" "/data/user_de/${DST}/${PKG}"
  _add_rule "/data/media/${SRC}" "/data/media/${DST}"
  _add_rule "/storage/emulated/${SRC}" "/storage/emulated/${DST}"
  if [ "$SRC" = "0" ]; then
    _add_rule "/data/data/${ESC_PKG}" "/data/user/${DST}/${PKG}"
  fi

  _text_dirs=""
  _db_ext_dirs=""
  case "$_root" in
    /data/media/*)
      [ -d "$_root/files" ] && [ ! -L "$_root/files" ] && _text_dirs="$_root/files" && _db_ext_dirs="$_root/files"
      ;;
    *)
      for _sub in shared_prefs files no_backup app_webview; do
        [ -d "$_root/$_sub" ] && [ ! -L "$_root/$_sub" ] && _text_dirs="${_text_dirs:+$_text_dirs }$_root/$_sub"
      done
      for _sub in files no_backup app_webview; do
        [ -d "$_root/$_sub" ] && [ ! -L "$_root/$_sub" ] && _db_ext_dirs="${_db_ext_dirs:+$_db_ext_dirs }$_root/$_sub"
      done
      ;;
  esac

  # 1. Plain-text config files: batch grep pre-filter first so sed only runs on real hits.
  _rw_tmp="${WORK:-/tmp}"
  if [ -n "$_text_dirs" ]; then
    _hits_file="$_rw_tmp/.rw_hits.$$"
    # shellcheck disable=SC2086
    find $_text_dirs -type f \( \
      -iname '*.xml' -o -iname '*.json' -o -iname '*.conf' -o -iname '*.cfg' \
      -o -iname '*.ini' -o -iname '*.prop' -o -iname '*.properties' \
      -o -iname '*.txt' -o -iname '*.prefs' \
    \) -exec grep -lE "$GREP_RE" {} + > "$_hits_file" 2>/dev/null || true
    while IFS= read -r _f; do
      [ -n "$_f" ] && [ -f "$_f" ] && [ ! -L "$_f" ] || continue
      assert_safe_dst_path "$_f"
      if is_binary_file "$_f"; then
        if binary_grep_match "$DB_GREP_RE" "$_f"; then
          log "WARNING: Binary config file contains User $SRC path strings (cannot safely patch with sed): ${_f#$_root/}"
        else
          log_file_only "SKIP binary file matching User $SRC path pattern: $_f"
        fi
        continue
      fi
      _o_uid=$(stat -c '%u' "$_f" 2>/dev/null)
      _o_gid=$(stat -c '%g' "$_f" 2>/dev/null)
      _o_mode=$(stat -c '%a' "$_f" 2>/dev/null)
      _o_ctx=$(ls -Zd "$_f" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0(:[A-Za-z0-9_,.-]+)?$' | grep -v ':unlabeled:' | head -n 1)
      log_file_only "--- PATH REWRITE MATCH: $_f ---"
      sed -i "$SED_EXPR" "$_f" || continue
      [ -n "$_o_uid" ] && [ -n "$_o_gid" ] && chown -h "$_o_uid:$_o_gid" "$_f" 2>/dev/null || chown -h "$TARGET_UID_NUM:$TARGET_UID_NUM" "$_f" 2>/dev/null || true
      [ -n "$_o_mode" ] && chmod "$_o_mode" "$_f" 2>/dev/null || true
      if [ "$SE_MODE" != "Disabled" ]; then
        [ -n "$_o_ctx" ] && chcon -h "$_o_ctx" "$_f" 2>/dev/null || chcon -h "$CTX" "$_f" 2>/dev/null || true
      fi
      PATCHED=$((PATCHED + 1))
      log "Rewrote User $SRC paths -> User $DST in ${_f#$_root/}"
    done < "$_hits_file"
    rm -f "$_hits_file"
  fi

  # 2. SQLite databases: check all non-sidecar files inside databases/ by header (handles extensionless Room DBs),
  #    plus *.db/*.sqlite/*.sqlite3 inside files/, no_backup/, app_webview/. Never run raw sed.
  _db_hits="$_rw_tmp/.rw_dbs.$$"
  : > "$_db_hits"
  case "$_root" in
    /data/media/*) ;;
    *)
      if [ -d "$_root/databases" ] && [ ! -L "$_root/databases" ]; then
        find "$_root/databases" -type f \
          ! -name '*-wal' ! -name '*-shm' ! -name '*-journal' \
          >> "$_db_hits" 2>/dev/null || true
      fi
      ;;
  esac
  if [ -n "$_db_ext_dirs" ]; then
    # shellcheck disable=SC2086
    find $_db_ext_dirs -type f \( -iname '*.db' -o -iname '*.sqlite' -o -iname '*.sqlite3' \) >> "$_db_hits" 2>/dev/null || true
  fi
  if [ -s "$_db_hits" ]; then
    while IFS= read -r _db; do
      [ -n "$_db" ] && [ -f "$_db" ] && [ ! -L "$_db" ] || continue
      is_sqlite_file "$_db" || continue
      rewrite_sqlite_db "$_db" "$CTX" "$DB_GREP_RE"
    done < "$_db_hits"
  fi
  rm -f "$_db_hits"

  # 3. Binary datastore/protobuf config files (e.g. Jetpack DataStore .preferences_pb):
  #    scan NUL-stripped content and warn if $SRC paths exist since neither sed nor sqlite3 can patch them safely.
  if [ -n "$_text_dirs" ]; then
    _pb_hits="$_rw_tmp/.rw_pb.$$"
    # shellcheck disable=SC2086
    find $_text_dirs -type f \( -iname '*.preferences_pb' -o -iname '*.pb' \) -size -10485760c > "$_pb_hits" 2>/dev/null || true
    while IFS= read -r _pb; do
      [ -n "$_pb" ] && [ -f "$_pb" ] && [ ! -L "$_pb" ] || continue
      is_sqlite_file "$_pb" && continue
      if binary_grep_match "$DB_GREP_RE" "$_pb"; then
        log "WARNING: Binary datastore/config contains User $SRC path strings (cannot safely patch with sed/sqlite3): ${_pb#$_root/}"
      fi
    done < "$_pb_hits"
    rm -f "$_pb_hits"
  fi
}

file_sha256() {
  [ -f "$1" ] || return 0
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" 2>/dev/null | awk '{ print $1; exit }'
  fi
}

verify_part_sha256() {
  META_F="$1.meta"
  V_PART="$2"
  V_FILE="$3"
  [ -f "$META_F" ] || return 0
  command -v sha256sum >/dev/null 2>&1 || return 0
  EXPECT=$(sed -n "s/^sha256_${V_PART}=\([0-9a-fA-F]\{64\}\)$/\1/p" "$META_F" | head -n 1)
  [ -n "$EXPECT" ] || return 0
  ACTUAL=$(file_sha256 "$V_FILE")
  [ -n "$ACTUAL" ] && [ "$ACTUAL" = "$EXPECT" ] || return 1
  return 0
}

# Read-only APK + split APK archive creation (never modifies /data/app).
backup_apks() {
  U_ID="$1"
  APK_PKG="$2"
  OUT_TAR="$3"
  SPLIT_COUNT=0
  STAGE="$WORK/apk_stage.$$"
  rm -rf "$STAGE"
  mkdir -p "$STAGE" || return 1
  APK_PATHS=$(pm path --user "$U_ID" "$APK_PKG" 2>/dev/null | tr -d '\r' | sed -n 's/^package://p')
  [ -n "$APK_PATHS" ] || { rm -rf "$STAGE"; fail "Could not resolve APK paths for $APK_PKG in User $U_ID."; }
  IDX_A=0
  while IFS= read -r ap; do
    [ -n "$ap" ] && [ -f "$ap" ] || continue
    IDX_A=$((IDX_A + 1))
    BN="${ap##*/}"
    case "$BN" in
      *.apk) ;;
      *) BN="part_${IDX_A}.apk" ;;
    esac
    # Guard against duplicate basenames
    [ -e "$STAGE/$BN" ] && BN="${IDX_A}_${BN}"
    cp "$ap" "$STAGE/$BN" || { rm -rf "$STAGE"; fail "Failed to copy APK $ap."; }
  done <<EOF
$APK_PATHS
EOF
  SPLIT_COUNT="$IDX_A"
  [ "$SPLIT_COUNT" -gt 0 ] || { rm -rf "$STAGE"; fail "No readable APK files found for $APK_PKG."; }
  log "Backing up $SPLIT_COUNT APK file(s)..."
  ( cd "$STAGE" && tar -cf "$OUT_TAR" ./*.apk ) || { rm -rf "$STAGE" "$OUT_TAR"; fail "Failed to archive APKs for $APK_PKG."; }
  rm -rf "$STAGE"
  tar_ok "$OUT_TAR" || { rm -f "$OUT_TAR"; fail "APK archive failed verification ($OUT_TAR)."; }
}

# Install single or split APKs from a verified archive into target user $2.
install_apks_from_tar() {
  APK_TAR="$1"
  I_UID="$2"
  I_INST="${3:-}"
  tar_ok "$APK_TAR" || fail "APK archive failed verification."
  INST_DIR="$WORK/apk_inst.$$"
  rm -rf "$INST_DIR"
  mkdir -p "$INST_DIR" || fail "Could not create APK staging directory."
  ( umask 022 && tar -xf "$APK_TAR" -C "$INST_DIR" ) || { rm -rf "$INST_DIR"; fail "Could not extract APK archive."; }

  # Validate archive only contains flat .apk files.
  APK_CNT=0
  for f in "$INST_DIR"/*; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    case "${f##*/}" in
      *.apk) APK_CNT=$((APK_CNT + 1)) ;;
      *) rm -rf "$INST_DIR"; fail "Unexpected non-APK entry inside APK archive: ${f##*/}" ;;
    esac
  done
  [ "$APK_CNT" -gt 0 ] || { rm -rf "$INST_DIR"; fail "APK archive contains no .apk files."; }

  INST_FLAG=""
  if [ -n "$I_INST" ] && valid_pkg "$I_INST"; then
    INST_FLAG="-i $I_INST"
  fi

  if [ "$APK_CNT" -eq 1 ]; then
    ONE_APK=$(ls "$INST_DIR"/*.apk 2>/dev/null | head -n 1)
    log "Installing base APK for $PKG into User $I_UID..."
    if [ -n "$INST_FLAG" ] && run_logged "pm install user $I_UID" pm install --user "$I_UID" -r -i "$I_INST" "$ONE_APK"; then
      :
    elif run_logged "pm install user $I_UID" pm install --user "$I_UID" -r "$ONE_APK"; then
      :
    else
      rm -rf "$INST_DIR"
      fail "APK install failed for $PKG in User $I_UID."
    fi
  else
    log "Installing $APK_CNT split APKs for $PKG into User $I_UID..."
    if [ -n "$INST_FLAG" ]; then
      CREATE_OUT=$(pm install-create --user "$I_UID" -r -i "$I_INST" 2>&1)
      RC_C=$?
      if [ "$RC_C" -ne 0 ]; then
        CREATE_OUT=$(pm install-create --user "$I_UID" -r 2>&1)
        RC_C=$?
      fi
    else
      CREATE_OUT=$(pm install-create --user "$I_UID" -r 2>&1)
      RC_C=$?
    fi
    SID=$(printf '%s\n' "$CREATE_OUT" | sed -n 's/.*\[\([0-9][0-9]*\)\].*/\1/p' | head -n 1)
    if [ "$RC_C" -ne 0 ] || [ -z "$SID" ]; then
      rm -rf "$INST_DIR"
      fail "pm install-create failed: $CREATE_OUT"
    fi
    log "Install session created: $SID"
    WRITE_OK=1
    for f in "$INST_DIR"/*.apk; do
      [ -f "$f" ] || continue
      FSZ=$(stat -c '%s' "$f" 2>/dev/null || wc -c < "$f" 2>/dev/null | tr -d ' ')
      FBN="${f##*/}"
      if ! run_logged "install-write $FBN" pm install-write -S "$FSZ" "$SID" "$FBN" "$f"; then
        WRITE_OK=0
        break
      fi
    done
    if [ "$WRITE_OK" != "1" ] || ! run_logged "install-commit $SID" pm install-commit "$SID"; then
      pm install-abandon "$SID" >/dev/null 2>&1 || true
      rm -rf "$INST_DIR"
      fail "Split APK install session failed for $PKG in User $I_UID."
    fi
  fi
  rm -rf "$INST_DIR"
  pm list packages --user "$I_UID" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" || fail "$PKG still absent in User $I_UID after APK install."
  log "APK install verified for $PKG in User $I_UID."
}

write_backup_meta() {
  META_FILE="$1"
  M_KIND="$2"
  M_PKG="$3"
  M_SRC_USER="$4"
  M_APP_ID="$5"
  M_VER="$6"
  M_TS="$7"
  M_PARTS="$8"
  M_SSAID="${9:-}"
  M_PREFIX="${META_FILE%.meta}"
  {
    echo "kind=$M_KIND"
    echo "pkg=$M_PKG"
    echo "src_user=$M_SRC_USER"
    echo "app_id=$M_APP_ID"
    echo "version_name=$M_VER"
    [ -n "${VER_CODE:-}" ] && echo "version_code=$VER_CODE"
    [ -n "${TARGET_SDK:-}" ] && echo "target_sdk=$TARGET_SDK"
    [ -n "${INSTALLER_PKG:-}" ] && echo "installer=$INSTALLER_PKG"
    [ -n "${SPLIT_COUNT:-}" ] && [ "${SPLIT_COUNT:-0}" -gt 0 ] 2>/dev/null && echo "split_count=$SPLIT_COUNT"
    [ -n "${IS_DISABLED:-}" ] && echo "disabled=$IS_DISABLED"
    echo "ts=$M_TS"
    echo "parts=$M_PARTS"
    [ -n "$M_SSAID" ] && echo "ssaid=$M_SSAID"
    for p in $M_PARTS; do
      PF=$(part_file "$M_PREFIX" "$p")
      if [ -n "$PF" ] && [ -f "$PF" ]; then
        SUM=$(file_sha256 "$PF")
        [ -n "$SUM" ] && echo "sha256_${p}=${SUM}"
      fi
    done
  } > "$META_FILE"
}

extract_pkg_meta() {
  D_DUMP="$1"
  D_USER="$2"
  VER_NAME=$(printf '%s\n' "$D_DUMP" | sed -n 's/.*versionName=\([^[:space:]]*\).*/\1/p' | head -n 1)
  VER_CODE=$(printf '%s\n' "$D_DUMP" | sed -n 's/.*versionCode=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  TARGET_SDK=$(printf '%s\n' "$D_DUMP" | sed -n 's/.*targetSdk=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  case "$TARGET_SDK" in ''|*[!0-9]*) TARGET_SDK=34 ;; esac
  INSTALLER_PKG=$(printf '%s\n' "$D_DUMP" | sed -n 's/.*installerPackageName=\([^[:space:]]*\).*/\1/p' | head -n 1)
  [ "$INSTALLER_PKG" = "null" ] && INSTALLER_PKG=""
  IS_DISABLED=0
  pm list packages -d --user "$D_USER" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" && IS_DISABLED=1
  SPLIT_COUNT=$(pm path --user "$D_USER" "$PKG" 2>/dev/null | tr -d '\r' | grep -c '^package:' || echo 0)
}

run_backup_pkg() {
  PKG="$1"
  ITEM_TS=$(date '+%Y%m%d_%H%M%S')
  valid_pkg "$PKG" || fail "Invalid package name: $PKG"
  pm list packages --user "$SRC" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" || fail "$PKG is not installed in User $SRC."

  PKG_DUMP=$(dumpsys package "$PKG" 2>&1)
  APP_ID=$(printf '%s\n' "$PKG_DUMP" | sed -n 's/.*appId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  [ -z "$APP_ID" ] && APP_ID=$(printf '%s\n' "$PKG_DUMP" | sed -n 's/.*userId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  echo "$APP_ID" | grep -qE '^[0-9]+$' || fail "Could not determine appId for $PKG."
  [ "$APP_ID" -ge 10000 ] || fail "Refusing system-UID package ($PKG, appId=$APP_ID < 10000)."
  extract_pkg_meta "$PKG_DUMP" "$SRC"

  SRC_CE="/data/user/$SRC/$PKG"
  SRC_DE="/data/user_de/$SRC/$PKG"
  SRC_EXT="/data/media/$SRC/Android/data/$PKG"
  SRC_OBB="/data/media/$SRC/Android/obb/$PKG"
  SRC_MEDIA="/data/media/$SRC/Android/media/$PKG"

  if [ "$STOP_SRC" = "1" ]; then
    run_logged "force-stop User $SRC app (opted in)" am force-stop --user "$SRC" "$PKG" || true
    sleep 0.3
  fi

  NEED_KB=$(( $(tree_kb "$SRC_CE") + $(tree_kb "$SRC_DE") ))
  [ "$INC_EXT" != "1" ] || NEED_KB=$(( NEED_KB + $(tree_kb "$SRC_EXT") ))
  [ "$INC_OBB" != "1" ] || NEED_KB=$(( NEED_KB + $(tree_kb "$SRC_OBB") ))
  [ "$INC_MEDIA" != "1" ] || NEED_KB=$(( NEED_KB + $(tree_kb "$SRC_MEDIA") ))
  if [ "$INC_APK" != "1" ]; then
    [ "$NEED_KB" -gt 0 ] || has_files "$SRC_CE" || has_files "$SRC_DE" || fail "User $SRC has no app data to back up for $PKG."
  fi
  check_free_space $(( NEED_KB + 65536 ))

  B="$BACKUP_DIR/${PKG}_u${SRC}_backup_${ITEM_TS}"
  log "Backing up $PKG from User $SRC (read-only) -> ${B##*/} (~$(( NEED_KB / 1024 )) MB data)..."
  [ "$INC_APK" != "1" ] || backup_apks "$SRC" "$PKG" "${B}_apk.tar"
  backup_tree "CE internal data" "$SRC_CE" "${B}_ce.tar"
  backup_tree "DE device-protected data" "$SRC_DE" "${B}_de.tar"
  [ "$INC_EXT" != "1" ] || backup_tree "Android/data" "$SRC_EXT" "${B}_ext.tar"
  [ "$INC_OBB" != "1" ] || backup_tree "Android/obb" "$SRC_OBB" "${B}_obb.tar"
  [ "$INC_MEDIA" != "1" ] || backup_tree "Android/media" "$SRC_MEDIA" "${B}_media.tar"

  PARTS=""
  for part in apk ce de ext obb media; do
    [ -f "${B}_$part.tar" ] && PARTS="${PARTS:+$PARTS }$part"
  done
  [ -n "$PARTS" ] || fail "Nothing was backed up for $PKG."
  echo "$PARTS" > "$B.set"
  save_user_perms "$SRC" "$PKG_DUMP" "${B}.perms"
  CAP_SSAID=$(grep '^SSAID|' "${B}.perms" 2>/dev/null | head -n 1 | cut -d'|' -f2)
  write_backup_meta "${B}.meta" "backup" "$PKG" "$SRC" "$APP_ID" "${VER_NAME:-unknown}" "$ITEM_TS" "$PARTS" "$CAP_SSAID"
  log "Backup set saved: ${B##*/}.set [$PARTS] (ver=${VER_NAME:-?}, perms/AppOps${CAP_SSAID:+/SSAID}, SHA-256)."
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

  B=""
  PREWIPE_CREATED=""
  ORIG_BACKUP_USER=""
  META_INSTALLER=""
  META_DISABLED="0"
  SE_MODE=$(getenforce 2>/dev/null || echo "Unknown")

  if [ "$ITEM_MODE" = "sync" ]; then
    pm list packages --user "$SRC" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" || fail "$PKG is not installed in Source User $SRC."
  else
    # Resolve and verify backup set BEFORE touching Target User or requiring the app to be installed.
    if [ -n "$BACKUP_BASE" ]; then
      BASE_ONLY="${BACKUP_BASE##*/}"
      echo "$BASE_ONLY" | grep -qxE '[A-Za-z0-9._-]+\.set' || fail "Invalid backup set name."
      B="$BACKUP_DIR/${BASE_ONLY%.set}"
    elif [ -f "$BACKUP_DIR/${PKG}_u${DST}_prewipe_${ITEM_RESTORE_TS}.set" ]; then
      B="$BACKUP_DIR/${PKG}_u${DST}_prewipe_${ITEM_RESTORE_TS}"
    elif [ -f "$BACKUP_DIR/${PKG}_u${DST}_backup_${ITEM_RESTORE_TS}.set" ]; then
      B="$BACKUP_DIR/${PKG}_u${DST}_backup_${ITEM_RESTORE_TS}"
    else
      B=""
    fi
    [ -n "$B" ] && [ -f "$B.set" ] || fail "No complete backup set found for $ITEM_RESTORE_TS."
    if [ -f "${B}.meta" ]; then
      ORIG_BACKUP_USER=$(sed -n 's/^src_user=\([0-9][0-9]*\)$/\1/p' "${B}.meta" | head -n 1)
      META_INSTALLER=$(sed -n 's/^installer=\([^[:space:]]*\)$/\1/p' "${B}.meta" | head -n 1)
      META_DISABLED=$(sed -n 's/^disabled=\([01]\)$/\1/p' "${B}.meta" | head -n 1)
    fi
    if [ -z "$ORIG_BACKUP_USER" ]; then
      B_NAME="${B##*/}"
      B_LEFT="${B_NAME%_backup_*}"
      B_LEFT="${B_LEFT%_prewipe_*}"
      ORIG_BACKUP_USER="${B_LEFT##*_u}"
    fi
    valid_uid "$ORIG_BACKUP_USER" && SRC="$ORIG_BACKUP_USER"
    for part in $(cat "$B.set"); do
      case "$part" in
        apk|ce|de|ext|obb|media) ;;
        *) fail "Corrupt backup set metadata ($part). Nothing was changed." ;;
      esac
      F=$(part_file "$B" "$part")
      [ -n "$F" ] && tar_ok "$F" || fail "Backup part '$part' is missing or damaged. Nothing was changed."
      verify_part_sha256 "$B" "$part" "$F" || fail "SHA-256 mismatch on backup part '$part'. Aborting before touching User $DST."
    done
    if [ -n "$(part_file "$B" ext)" ] && [ ! -d "/data/media/$DST/Android/data" ]; then
      fail "/data/media/$DST/Android/data is missing. Open User $DST once, then retry. App data was not touched."
    fi
    if ! pm list packages --user "$DST" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG"; then
      APK_TAR=$(part_file "$B" apk)
      if [ -n "$APK_TAR" ]; then
        install_apks_from_tar "$APK_TAR" "$DST" "$META_INSTALLER"
      else
        fail "$PKG is not installed in User $DST and backup has no APK archive."
      fi
    elif [ -n "$(part_file "$B" apk)" ]; then
      log "APK archive present; $PKG already installed in User $DST, skipping APK reinstall."
    fi
    [ "$META_DISABLED" = "1" ] && log "NOTE: $PKG was disabled in origin User ${SRC:-?} (reference only)."
    if [ -n "$(part_file "$B" obb)" ] && [ ! -d "/data/media/$DST/Android/obb" ]; then
      mkdir -p "/data/media/$DST/Android/obb" 2>/dev/null || true
      chown media_rw:ext_obb_rw "/data/media/$DST/Android/obb" 2>/dev/null || chown media_rw:media_rw "/data/media/$DST/Android/obb" 2>/dev/null || true
      chmod 2771 "/data/media/$DST/Android/obb" 2>/dev/null || true
      [ "$SE_MODE" != "Disabled" ] && restorecon -F "/data/media/$DST/Android/obb" >/dev/null 2>&1 || true
    fi
    if [ -n "$(part_file "$B" media)" ] && [ ! -d "/data/media/$DST/Android/media" ]; then
      mkdir -p "/data/media/$DST/Android/media" 2>/dev/null || true
      chown media_rw:media_rw "/data/media/$DST/Android/media" 2>/dev/null || true
      chmod 2770 "/data/media/$DST/Android/media" 2>/dev/null || true
      [ "$SE_MODE" != "Disabled" ] && restorecon -F "/data/media/$DST/Android/media" >/dev/null 2>&1 || true
    fi
    run_logged "stop target" am force-stop --user "$DST" "$PKG" || true
  fi

  PKG_DUMP=$(dumpsys package "$PKG" 2>&1)
  log_file_only "--- DUMPSYS PACKAGE SNIPPET ($PKG) ---"
  log_file_only "$(printf '%s\n' "$PKG_DUMP" | grep -E 'appId=|userId=|codePath=|versionName=|targetSdk=|User '"${SRC:-0}"':|User '"$DST"':|installed=' | head -n 30)"

  APP_ID=$(printf '%s\n' "$PKG_DUMP" | sed -n 's/.*appId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  [ -z "$APP_ID" ] && APP_ID=$(printf '%s\n' "$PKG_DUMP" | sed -n 's/.*userId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
  echo "$APP_ID" | grep -qE '^[0-9]+$' || fail "Could not determine appId for $PKG."
  [ "$APP_ID" -ge 10000 ] || fail "Refusing system-UID package ($PKG, appId=$APP_ID < 10000)."
  extract_pkg_meta "$PKG_DUMP" "$DST"

  SRC_CE=""; SRC_DE=""; SRC_EXT=""; SRC_OBB=""; SRC_MEDIA=""
  if [ "$ITEM_MODE" = "sync" ]; then
    SRC_CE="/data/user/$SRC/$PKG"
    SRC_DE="/data/user_de/$SRC/$PKG"
    SRC_EXT="/data/media/$SRC/Android/data/$PKG"
    SRC_OBB="/data/media/$SRC/Android/obb/$PKG"
    SRC_MEDIA="/data/media/$SRC/Android/media/$PKG"
  fi
  DST_CE="/data/user/$DST/$PKG"
  DST_DE="/data/user_de/$DST/$PKG"
  DST_EXT="/data/media/$DST/Android/data/$PKG"
  DST_OBB="/data/media/$DST/Android/obb/$PKG"
  DST_MEDIA="/data/media/$DST/Android/media/$PKG"

  APP_NUM=$((APP_ID - 10000))
  TARGET_UID_NUM=$((DST * 100000 + APP_ID))
  TARGET_UID_NAME="u${DST}_a${APP_NUM}"
  SE_REF="${SRC_CE:-$DST_CE}"
  SRC_SE_TYPE=$(ls -Zd "$SE_REF" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0' | grep -v ':unlabeled:' | sed -n 's/^u:object_r:\([^:]*\):.*/\1/p' | head -n 1)
  CALC_CTX="u:object_r:${SRC_SE_TYPE:-app_data_file}:s0:c$((APP_NUM % 256)),c$((256 + APP_NUM / 256 % 256)),c$((512 + DST % 256)),c$((768 + DST / 256 % 256))"

  log "Verified $PKG | appId=$APP_ID | Target UID=$TARGET_UID_NAME ($TARGET_UID_NUM) | targetSdk=$TARGET_SDK | SELinux=$SE_MODE"

  for d in "$DST_CE" "$DST_DE" "$DST_EXT" "$DST_OBB" "$DST_MEDIA"; do
    assert_safe_dst_path "$d"
  done

  check_free_space 65536

  if [ "$ITEM_MODE" = "sync" ]; then
    log_file_only "--- PRE-SYNC SOURCE USER $SRC CONTENTS (READ-ONLY) ---"
    log_file_only "$(ls -laZ "$SRC_CE" 2>&1)"
    [ -d "$SRC_CE" ] || fail "Source CE directory missing: $SRC_CE"

    run_logged "stop target" am force-stop --user "$DST" "$PKG" || true
    if [ "$STOP_SRC" = "1" ]; then
      run_logged "force-stop Source User $SRC app (opted in)" am force-stop --user "$SRC" "$PKG" || true
    fi
    sleep 0.3

    if ! has_files "$SRC_CE" && ! has_files "$SRC_DE" \
      && ! { [ "$INC_EXT" = "1" ] && has_files "$SRC_EXT"; } \
      && ! { [ "$INC_OBB" = "1" ] && has_files "$SRC_OBB"; } \
      && ! { [ "$INC_MEDIA" = "1" ] && has_files "$SRC_MEDIA"; }; then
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
  fi

  if [ "$BACKUP_TARGET" = "1" ]; then
    RB="$BACKUP_DIR/${PKG}_u${DST}_prewipe_${ITEM_TS}"
    WANT_VOLATILE="$INC_VOLATILE"
    INC_VOLATILE=1
    if has_files "$DST_CE" || has_files "$DST_DE" || has_files "$DST_EXT" || has_files "$DST_OBB" || has_files "$DST_MEDIA"; then
      check_free_space $(( $(tree_kb "$DST_CE") + $(tree_kb "$DST_DE") + $(tree_kb "$DST_EXT") + $(tree_kb "$DST_OBB") + $(tree_kb "$DST_MEDIA") + 65536 ))
      backup_tree "Target internal data" "$DST_CE" "${RB}_ce.tar"
      backup_tree "Target device-protected data" "$DST_DE" "${RB}_de.tar"
      backup_tree "Target Android/data" "$DST_EXT" "${RB}_ext.tar"
      backup_tree "Target Android/obb" "$DST_OBB" "${RB}_obb.tar"
      backup_tree "Target Android/media" "$DST_MEDIA" "${RB}_media.tar"
    fi
    INC_VOLATILE="$WANT_VOLATILE"
    PARTS=""
    for part in ce de ext obb media; do
      [ -f "${RB}_$part.tar" ] && PARTS="${PARTS:+$PARTS }$part"
    done
    if [ -n "$PARTS" ]; then
      echo "$PARTS" > "$RB.set"
      save_user_perms "$DST" "$PKG_DUMP" "${RB}.perms"
      CAP_SSAID=$(grep '^SSAID|' "${RB}.perms" 2>/dev/null | head -n 1 | cut -d'|' -f2)
      write_backup_meta "${RB}.meta" "prewipe" "$PKG" "$DST" "$APP_ID" "${VER_NAME:-unknown}" "$ITEM_TS" "$PARTS" "$CAP_SSAID"
      PREWIPE_CREATED="$RB"
    fi
  fi

  COPY_KB=0
  if [ "$ITEM_MODE" = "sync" ]; then
    COPY_KB=$(( $(tree_kb "$SRC_CE") + $(tree_kb "$SRC_DE") ))
    [ "$INC_EXT" != "1" ] || COPY_KB=$(( COPY_KB + $(tree_kb "$SRC_EXT") ))
    [ "$INC_OBB" != "1" ] || COPY_KB=$(( COPY_KB + $(tree_kb "$SRC_OBB") ))
    [ "$INC_MEDIA" != "1" ] || COPY_KB=$(( COPY_KB + $(tree_kb "$SRC_MEDIA") ))
  else
    for part in ce de ext obb media; do
      F=$(part_file "$B" "$part")
      [ -z "$F" ] || COPY_KB=$(( COPY_KB + $(du -sk "$F" | awk '{print $1}') * 2 ))
    done
  fi
  check_free_space $(( COPY_KB + 32768 ))

  if [ "$ITEM_MODE" = "sync" ]; then
    log "Copying ~$(( COPY_KB / 1024 )) MB from User $SRC -> User $DST..."
    apply_data copy "" "$PREWIPE_CREATED"
  else
    log "Restoring ${B##*/} (origin User ${SRC:-?}) -> User $DST..."
    apply_data restore "$B" ""
  fi

  if [ "$FIX_XML" = "1" ] && [ -n "$SRC" ] && [ "$SRC" != "$DST" ]; then
    PATCHED=0
    DB_PATCHED=0
    rewrite_paths "$DST_CE"
    rewrite_paths "$DST_DE"
    [ "$INC_EXT" = "1" ] && [ -d "$DST_EXT" ] && rewrite_paths "$DST_EXT"
    if [ "$PATCHED" -eq 0 ] && [ "$DB_PATCHED" -eq 0 ]; then
      log "No hardcoded User $SRC paths found."
    else
      log "Path rewrite complete: $PATCHED text file(s), $DB_PATCHED SQLite DB(s) updated."
    fi
  fi

  if [ "$ITEM_MODE" = "restore" ]; then
    restore_saved_perms "${B}.perms"
  elif [ "$COPY_PERMS" = "1" ]; then
    log "Mirroring runtime permissions & AppOps from User $SRC to User $DST..."
    TMP_PERMS="$WORK/.sync_perms.$$"
    save_user_perms "$SRC" "$PKG_DUMP" "$TMP_PERMS"
    restore_saved_perms "$TMP_PERMS"
    rm -f "$TMP_PERMS"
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
log "Args: MODE=$MODE PKG=${PKG:-$MODE($#)} SRC=$SRC DST=$DST BACKUP_TARGET=$BACKUP_TARGET INC_EXT=$INC_EXT INC_OBB=$INC_OBB INC_MEDIA=$INC_MEDIA INC_CACHE=$INC_CACHE FIX_XML=$FIX_XML COPY_PERMS=$COPY_PERMS INC_VOLATILE=$INC_VOLATILE STOP_SRC=$STOP_SRC $RESTORE_TS $BACKUP_BASE"
log_file_only "--- ENV SNAPSHOT ---"
log_file_only "id: $(id 2>&1)"
log_file_only "uname: $(uname -a 2>&1)"
log_file_only "device: $(getprop ro.product.model) | Android $(getprop ro.build.version.release) (SDK $(getprop ro.build.version.sdk))"
log_file_only "selinux: $(getenforce 2>&1)"
log_file_only "PATH: $PATH"

if [ "$MODE" = "backup" ]; then
  valid_uid "$SRC" || fail "SAFETY ABORT: Source must be a valid Android user ID (got '$SRC')."
elif [ "$MODE" = "restore" ]; then
  valid_uid "$DST" || fail "SAFETY ABORT: Target must be a valid Android user ID (got '$DST')."
else
  valid_uid "$DST" || fail "SAFETY ABORT: Target must be a valid Android user ID (got '$DST')."
  valid_uid "$SRC" || fail "SAFETY ABORT: Source must be a valid Android user ID (got '$SRC')."
  [ "$SRC" != "$DST" ] || fail "SAFETY ABORT: Source User $SRC and Target User $DST cannot be the same. Source is strictly read-only."
fi

USERS_OUT=$(pm list users 2>&1)
DU_OUT=$(dumpsys user 2>/dev/null)
log_file_only "--- PM LIST USERS ---"
log_file_only "$USERS_OUT"

if [ "$MODE" = "backup" ]; then
  [ $# -gt 0 ] || fail "No packages specified for backup."
  for p in "$@"; do
    valid_pkg "$p" || fail "Invalid package name in backup: $p"
  done
  check_user_unlocked "$SRC" "$USERS_OUT" "$DU_OUT" || fail "User $SRC is not running/unlocked."

  TOTAL=$#
  IDX=0
  OK_CNT=0
  FAIL_CNT=0
  FAILED_LIST=""

  log "Starting standalone backup of $TOTAL app(s) from User $SRC (strictly read-only)."
  for p in "$@"; do
    IDX=$((IDX + 1))
    log "=== [$IDX/$TOTAL] Backing up $p ==="
    if (
      IN_ITEM_SUBSHELL=1
      trap - EXIT INT TERM
      run_backup_pkg "$p"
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
    log "Backup complete! $OK_CNT/$TOTAL app(s) backed up cleanly from User $SRC."
    echo "DONE" > "$STATUS"
  else
    log "Backup finished with errors: $OK_CNT succeeded, $FAIL_CNT failed ($FAILED_LIST)."
    echo "FAILED" > "$STATUS"
  fi
elif [ "$MODE" = "batch" ]; then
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
      trap restore_kept EXIT
      trap 'exit 1' INT TERM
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