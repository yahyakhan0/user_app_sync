#!/system/bin/sh
export PATH="/system/bin:/system/xbin:/vendor/bin:/data/adb/ksu/bin:$PATH"

WORK="/data/adb/user_app_sync_work"
BACKUP_DIR="/data/adb/user_app_sync_backups"
LOG_DIR="/data/adb/user_app_sync_logs"
DBG_LOG="$LOG_DIR/webui_debug.log"

mkdir -p "$WORK" "$BACKUP_DIR" "$LOG_DIR"
chmod 0700 "$WORK" "$BACKUP_DIR" "$LOG_DIR" 2>/dev/null

dbg() {
  if [ -f "$DBG_LOG" ]; then
    SZ=$(wc -c < "$DBG_LOG" 2>/dev/null || echo 0)
    [ "$SZ" -gt 1048576 ] && mv -f "$DBG_LOG" "$DBG_LOG.old"
  fi
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$DBG_LOG"
  chmod 0600 "$DBG_LOG" 2>/dev/null
}

valid_uid() {
  case "$1" in
    0) return 0 ;;
    ''|0*|*[!0-9]*) return 1 ;;
    *) return 0 ;;
  esac
}

valid_pair() {
  valid_uid "$1" || return 1
  valid_uid "$2" || return 1
  [ "$1" != "$2" ]
}

valid_pkg() {
  case "$1" in
    ''|.*|*.|*..*|*[!A-Za-z0-9._]*) return 1 ;;
    *.*) return 0 ;;
    *) return 1 ;;
  esac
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

MODDIR=$(cd "${0%/*}/.." 2>/dev/null && pwd)
CMD="${1:-}"

case "$CMD" in
  version)
    if [ -f "$MODDIR/module.prop" ]; then
      grep -E '^(version|versionCode)=' "$MODDIR/module.prop"
    fi
    ;;

  users)
    OUT=$(pm list users 2>&1)
    RC=$?
    DU=$(dumpsys user 2>/dev/null)
    HAS_STATE=0
    printf '%s\n' "$DU" | grep -qE 'State:|Started users state:' && HAS_STATE=1
    dbg "inspect users (rc=$RC has_state=$HAS_STATE)"
    printf '%s\n' "$OUT" | tr '|' ' ' | sed -n 's/.*UserInfo{\([0-9][0-9]*\):\(.*\):[0-9a-fA-F][0-9a-fA-F]*}\(.*\)/\1|\2|\3/p' | while IFS='|' read -r id name state; do
      running=0
      if [ "$HAS_STATE" -eq 1 ]; then
        check_user_unlocked "$id" "$OUT" "$DU" && running=1
      else
        echo "$state" | grep -q 'running' && running=1
      fi
      echo "$id|$name|$running"
    done
    ;;

  packages)
    SRC="$2"
    DST="$3"
    SYS="${4:-0}"
    valid_uid "$SRC" || { dbg "inspect packages invalid src=$SRC"; exit 1; }
    if [ -n "$DST" ] && [ "$DST" != "-" ]; then
      valid_uid "$DST" || { dbg "inspect packages invalid dst=$DST"; exit 1; }
    else
      DST=""
    fi
    FLAG="-3"
    [ "$SYS" = "1" ] && FLAG=""
    dbg "inspect packages src=$SRC dst=${DST:-none} sys=$SYS"
    # Output: package|inSource|inTarget, for every app in either user.
    {
      pm list packages $FLAG --user "$SRC" 2>/dev/null | tr -d '\r' | sed -n 's/^package:\([^[:space:]]*\).*/S \1/p'
      if [ -n "$DST" ] && [ "$DST" != "$SRC" ]; then
        pm list packages $FLAG --user "$DST" 2>/dev/null | tr -d '\r' | sed -n 's/^package:\([^[:space:]]*\).*/D \1/p'
      fi
    } | awk '
      $1 == "S" { src[$2] = 1; all[$2] = 1 }
      $1 == "D" { dst[$2] = 1; all[$2] = 1 }
      END { for (p in all) print p "|" ((p in src) ? 1 : 0) "|" ((p in dst) ? 1 : 0) }
    ' | sort
    ;;

  app_info)
    PKG="$2"
    SRC="$3"
    DST="$4"
    valid_pkg "$PKG" || { dbg "inspect app_info invalid pkg=$PKG"; exit 1; }
    valid_pair "$SRC" "$DST" || { dbg "inspect app_info invalid pair src=$SRC dst=$DST"; exit 1; }

    DUMP=$(dumpsys package "$PKG" 2>/dev/null)
    APP_ID=$(printf '%s\n' "$DUMP" | sed -n 's/.*appId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
    [ -z "$APP_ID" ] && APP_ID=$(printf '%s\n' "$DUMP" | sed -n 's/.*userId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
    [ -z "$APP_ID" ] && APP_ID=0

    if [ "$APP_ID" -lt 10000 ] 2>/dev/null; then
      TARGET_UID_STR="System UID ($APP_ID - blocked)"
      CTX="Blocked (< 10000)"
    else
      APP_NUM=$((APP_ID - 10000))
      DST_UID_NUM=$((DST * 100000 + APP_ID))
      SRC_SE_TYPE=$(ls -Zd "/data/user/$SRC/$PKG" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0' | grep -v ':unlabeled:' | sed -n 's/^u:object_r:\([^:]*\):.*/\1/p' | head -n 1)
      CTX="u:object_r:${SRC_SE_TYPE:-app_data_file}:s0:c$((APP_NUM % 256)),c$((256 + APP_NUM / 256 % 256)),c$((512 + DST % 256)),c$((768 + DST / 256 % 256))"
      TARGET_UID_STR="u${DST}_a${APP_NUM} ($DST_UID_NUM)"
    fi

    IN_SRC=0; pm list packages --user "$SRC" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" && IN_SRC=1
    IN_DST=0; pm list packages --user "$DST" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" && IN_DST=1

    SRC_CE_SZ=$(du -sh "/data/user/$SRC/$PKG" 2>/dev/null | awk '{print $1}')
    SRC_DE_SZ=$(du -sh "/data/user_de/$SRC/$PKG" 2>/dev/null | awk '{print $1}')
    SRC_EXT_SZ=$(du -sh "/data/media/$SRC/Android/data/$PKG" 2>/dev/null | awk '{print $1}')
    SRC_OBB_SZ=$(du -sh "/data/media/$SRC/Android/obb/$PKG" 2>/dev/null | awk '{print $1}')
    SRC_MEDIA_SZ=$(du -sh "/data/media/$SRC/Android/media/$PKG" 2>/dev/null | awk '{print $1}')
    DST_CE_SZ=$(du -sh "/data/user/$DST/$PKG" 2>/dev/null | awk '{print $1}')
    DST_DE_SZ=$(du -sh "/data/user_de/$DST/$PKG" 2>/dev/null | awk '{print $1}')
    DST_EXT_SZ=$(du -sh "/data/media/$DST/Android/data/$PKG" 2>/dev/null | awk '{print $1}')
    DST_OBB_SZ=$(du -sh "/data/media/$DST/Android/obb/$PKG" 2>/dev/null | awk '{print $1}')
    DST_MEDIA_SZ=$(du -sh "/data/media/$DST/Android/media/$PKG" 2>/dev/null | awk '{print $1}')

    KEYSTORE_WARN=0
    if ls "/data/user/$SRC/$PKG/shared_prefs/" 2>/dev/null | grep -qiE 'crypto|encrypt|tink|keystore|security|masterkey'; then
      KEYSTORE_WARN=1
    fi

    dbg "app_info pkg=$PKG src=$SRC dst=$DST appId=$APP_ID in_dst=$IN_DST src_ce=${SRC_CE_SZ:-0} src_de=${SRC_DE_SZ:-0} src_ext=${SRC_EXT_SZ:-0} src_obb=${SRC_OBB_SZ:-0} src_media=${SRC_MEDIA_SZ:-0} ks=$KEYSTORE_WARN"

    echo "SRC_USER=$SRC"
    echo "DST_USER=$DST"
    echo "APP_ID=$APP_ID"
    echo "TARGET_UID=$TARGET_UID_STR"
    echo "TARGET_CTX=$CTX"
    echo "IN_SRC=$IN_SRC"
    echo "IN_DST=$IN_DST"
    echo "SRC_CE_SZ=${SRC_CE_SZ:-0}"
    echo "SRC_DE_SZ=${SRC_DE_SZ:-0}"
    echo "SRC_EXT_SZ=${SRC_EXT_SZ:-0}"
    echo "SRC_OBB_SZ=${SRC_OBB_SZ:-0}"
    echo "SRC_MEDIA_SZ=${SRC_MEDIA_SZ:-0}"
    echo "DST_CE_SZ=${DST_CE_SZ:-0}"
    echo "DST_DE_SZ=${DST_DE_SZ:-0}"
    echo "DST_EXT_SZ=${DST_EXT_SZ:-0}"
    echo "DST_OBB_SZ=${DST_OBB_SZ:-0}"
    echo "DST_MEDIA_SZ=${DST_MEDIA_SZ:-0}"
    echo "KEYSTORE_WARN=$KEYSTORE_WARN"
    ;;

  batch_info)
    SRC="$2"
    DST="$3"
    shift 3
    valid_pair "$SRC" "$DST" || { dbg "inspect batch_info invalid pair src=$SRC dst=$DST"; exit 1; }
    TMP_DST="$WORK/.batch_dst.$$"
    TMP_UIDS="$WORK/.batch_uids.$$"
    pm list packages --user "$DST" 2>/dev/null | tr -d '\r' | sed -n 's/^package:\([^[:space:]]*\).*/\1/p' > "$TMP_DST"
    pm list packages -U --user "$SRC" 2>/dev/null | tr -d '\r' > "$TMP_UIDS"
    for PKG in "$@"; do
      valid_pkg "$PKG" || continue
      APP_ID=$(awk -v p="package:$PKG" '$1 == p { for (i=2; i<=NF; i++) if ($i ~ /^uid:/) { sub(/^uid:/, "", $i); sub(/,.*/, "", $i); print $i; exit } }' "$TMP_UIDS" 2>/dev/null)
      # Strip user prefix if pm reports full UID (user * 100000 + appId)
      if [ -n "$APP_ID" ] && [ "$APP_ID" -ge 100000 ] 2>/dev/null; then
        APP_ID=$((APP_ID % 100000))
      fi
      if [ -z "$APP_ID" ]; then
        DUMP=$(dumpsys package "$PKG" 2>/dev/null)
        APP_ID=$(printf '%s\n' "$DUMP" | sed -n 's/.*appId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
        [ -z "$APP_ID" ] && APP_ID=$(printf '%s\n' "$DUMP" | sed -n 's/.*userId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
      fi
      echo "$APP_ID" | grep -qxE '[0-9]+' || APP_ID=0
      IN_DST=0
      grep -qxF "$PKG" "$TMP_DST" 2>/dev/null && IN_DST=1
      KEYSTORE_WARN=0
      if ls "/data/user/$SRC/$PKG/shared_prefs/" 2>/dev/null | grep -qiE 'crypto|encrypt|tink|keystore|security|masterkey'; then
        KEYSTORE_WARN=1
      fi
      SRC_CE_SZ=$(du -sh "/data/user/$SRC/$PKG" 2>/dev/null | awk '{print $1}')
      DST_CE_SZ=$(du -sh "/data/user/$DST/$PKG" 2>/dev/null | awk '{print $1}')
      echo "$PKG|$APP_ID|$IN_DST|$KEYSTORE_WARN|${SRC_CE_SZ:-0}|${DST_CE_SZ:-0}"
    done
    rm -f "$TMP_DST" "$TMP_UIDS"
    ;;

  app_meta)
    PKG="$2"
    SRC="$3"
    DST="$4"
    valid_pkg "$PKG" || { dbg "inspect app_meta invalid pkg=$PKG"; exit 1; }
    valid_pair "$SRC" "$DST" || { dbg "inspect app_meta invalid pair src=$SRC dst=$DST"; exit 1; }

    DUMP=$(dumpsys package "$PKG" 2>/dev/null)
    APP_ID=$(printf '%s\n' "$DUMP" | sed -n 's/.*appId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
    [ -z "$APP_ID" ] && APP_ID=$(printf '%s\n' "$DUMP" | sed -n 's/.*userId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
    [ -z "$APP_ID" ] && APP_ID=0

    if [ "$APP_ID" -lt 10000 ] 2>/dev/null; then
      TARGET_UID_STR="System UID ($APP_ID - blocked)"
      CTX="Blocked (< 10000)"
    else
      APP_NUM=$((APP_ID - 10000))
      DST_UID_NUM=$((DST * 100000 + APP_ID))
      SRC_SE_TYPE=$(ls -Zd "/data/user/$SRC/$PKG" 2>/dev/null | tr -d '\r' | tr ' \t' '\n\n' | grep -E '^u:object_r:[^:]+:s0' | grep -v ':unlabeled:' | sed -n 's/^u:object_r:\([^:]*\):.*/\1/p' | head -n 1)
      CTX="u:object_r:${SRC_SE_TYPE:-app_data_file}:s0:c$((APP_NUM % 256)),c$((256 + APP_NUM / 256 % 256)),c$((512 + DST % 256)),c$((768 + DST / 256 % 256))"
      TARGET_UID_STR="u${DST}_a${APP_NUM} ($DST_UID_NUM)"
    fi

    IN_SRC=0; pm list packages --user "$SRC" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" && IN_SRC=1
    IN_DST=0; pm list packages --user "$DST" 2>/dev/null | tr -d '\r' | grep -qxF "package:$PKG" && IN_DST=1

    KEYSTORE_WARN=0
    if ls "/data/user/$SRC/$PKG/shared_prefs/" 2>/dev/null | grep -qiE 'crypto|encrypt|tink|keystore|security|masterkey'; then
      KEYSTORE_WARN=1
    fi

    dbg "app_meta pkg=$PKG src=$SRC dst=$DST appId=$APP_ID in_dst=$IN_DST ks=$KEYSTORE_WARN"
    echo "SRC_USER=$SRC"
    echo "DST_USER=$DST"
    echo "APP_ID=$APP_ID"
    echo "TARGET_UID=$TARGET_UID_STR"
    echo "TARGET_CTX=$CTX"
    echo "IN_SRC=$IN_SRC"
    echo "IN_DST=$IN_DST"
    echo "KEYSTORE_WARN=$KEYSTORE_WARN"
    ;;

  app_sizes)
    PKG="$2"
    SRC="$3"
    DST="$4"
    valid_pkg "$PKG" || { dbg "inspect app_sizes invalid pkg=$PKG"; exit 1; }
    valid_pair "$SRC" "$DST" || { dbg "inspect app_sizes invalid pair src=$SRC dst=$DST"; exit 1; }

    SRC_CE_SZ=$(du -sh "/data/user/$SRC/$PKG" 2>/dev/null | awk '{print $1}')
    SRC_DE_SZ=$(du -sh "/data/user_de/$SRC/$PKG" 2>/dev/null | awk '{print $1}')
    SRC_EXT_SZ=$(du -sh "/data/media/$SRC/Android/data/$PKG" 2>/dev/null | awk '{print $1}')
    SRC_OBB_SZ=$(du -sh "/data/media/$SRC/Android/obb/$PKG" 2>/dev/null | awk '{print $1}')
    SRC_MEDIA_SZ=$(du -sh "/data/media/$SRC/Android/media/$PKG" 2>/dev/null | awk '{print $1}')
    DST_CE_SZ=$(du -sh "/data/user/$DST/$PKG" 2>/dev/null | awk '{print $1}')
    DST_DE_SZ=$(du -sh "/data/user_de/$DST/$PKG" 2>/dev/null | awk '{print $1}')
    DST_EXT_SZ=$(du -sh "/data/media/$DST/Android/data/$PKG" 2>/dev/null | awk '{print $1}')
    DST_OBB_SZ=$(du -sh "/data/media/$DST/Android/obb/$PKG" 2>/dev/null | awk '{print $1}')
    DST_MEDIA_SZ=$(du -sh "/data/media/$DST/Android/media/$PKG" 2>/dev/null | awk '{print $1}')

    dbg "app_sizes pkg=$PKG src=$SRC dst=$DST src_ce=${SRC_CE_SZ:-0} src_de=${SRC_DE_SZ:-0} src_ext=${SRC_EXT_SZ:-0} src_obb=${SRC_OBB_SZ:-0} src_media=${SRC_MEDIA_SZ:-0}"
    echo "SRC_CE_SZ=${SRC_CE_SZ:-0}"
    echo "SRC_DE_SZ=${SRC_DE_SZ:-0}"
    echo "SRC_EXT_SZ=${SRC_EXT_SZ:-0}"
    echo "SRC_OBB_SZ=${SRC_OBB_SZ:-0}"
    echo "SRC_MEDIA_SZ=${SRC_MEDIA_SZ:-0}"
    echo "DST_CE_SZ=${DST_CE_SZ:-0}"
    echo "DST_DE_SZ=${DST_DE_SZ:-0}"
    echo "DST_EXT_SZ=${DST_EXT_SZ:-0}"
    echo "DST_OBB_SZ=${DST_OBB_SZ:-0}"
    echo "DST_MEDIA_SZ=${DST_MEDIA_SZ:-0}"
    ;;

  batch_meta)
    SRC="$2"
    DST="$3"
    shift 3
    valid_pair "$SRC" "$DST" || { dbg "inspect batch_meta invalid pair src=$SRC dst=$DST"; exit 1; }
    TMP_DST="$WORK/.batch_dst.$$"
    TMP_UIDS="$WORK/.batch_uids.$$"
    pm list packages --user "$DST" 2>/dev/null | tr -d '\r' | sed -n 's/^package:\([^[:space:]]*\).*/\1/p' > "$TMP_DST"
    pm list packages -U --user "$SRC" 2>/dev/null | tr -d '\r' > "$TMP_UIDS"
    for PKG in "$@"; do
      valid_pkg "$PKG" || continue
      APP_ID=$(awk -v p="package:$PKG" '$1 == p { for (i=2; i<=NF; i++) if ($i ~ /^uid:/) { sub(/^uid:/, "", $i); sub(/,.*/, "", $i); print $i; exit } }' "$TMP_UIDS" 2>/dev/null)
      if [ -n "$APP_ID" ] && [ "$APP_ID" -ge 100000 ] 2>/dev/null; then
        APP_ID=$((APP_ID % 100000))
      fi
      if [ -z "$APP_ID" ]; then
        DUMP=$(dumpsys package "$PKG" 2>/dev/null)
        APP_ID=$(printf '%s\n' "$DUMP" | sed -n 's/.*appId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
        [ -z "$APP_ID" ] && APP_ID=$(printf '%s\n' "$DUMP" | sed -n 's/.*userId=\([0-9][0-9]*\).*/\1/p' | head -n 1)
      fi
      echo "$APP_ID" | grep -qxE '[0-9]+' || APP_ID=0
      IN_DST=0
      grep -qxF "$PKG" "$TMP_DST" 2>/dev/null && IN_DST=1
      KEYSTORE_WARN=0
      if ls "/data/user/$SRC/$PKG/shared_prefs/" 2>/dev/null | grep -qiE 'crypto|encrypt|tink|keystore|security|masterkey'; then
        KEYSTORE_WARN=1
      fi
      echo "$PKG|$APP_ID|$IN_DST|$KEYSTORE_WARN"
    done
    rm -f "$TMP_DST" "$TMP_UIDS"
    ;;

  batch_sizes)
    SRC="$2"
    DST="$3"
    shift 3
    valid_pair "$SRC" "$DST" || { dbg "inspect batch_sizes invalid pair src=$SRC dst=$DST"; exit 1; }
    for PKG in "$@"; do
      valid_pkg "$PKG" || continue
      SRC_CE_SZ=$(du -sh "/data/user/$SRC/$PKG" 2>/dev/null | awk '{print $1}')
      DST_CE_SZ=$(du -sh "/data/user/$DST/$PKG" 2>/dev/null | awk '{print $1}')
      echo "$PKG|${SRC_CE_SZ:-0}|${DST_CE_SZ:-0}"
    done
    ;;

  backups)
    ls -lht "$BACKUP_DIR"/*.set 2>/dev/null | awk '{
      dt = ($6 ~ /^[0-9]{4}-/) ? ($6 " " $7) : ($6 " " $7 " " $8)
      print $NF "|" dt
    }' | while IFS='|' read -r path dt; do
      [ -f "$path" ] || continue
      base="${path##*/}"
      noext="${base%.set}"
      kind=""
      ts=""
      left=""
      case "$noext" in
        *_backup_[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9])
          kind="backup"
          ts="${noext##*_backup_}"
          left="${noext%_backup_*}"
          ;;
        *_prewipe_[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9])
          kind="prewipe"
          ts="${noext##*_prewipe_}"
          left="${noext%_prewipe_*}"
          ;;
        *) continue ;;
      esac
      uid="${left##*_u}"
      pkg="${left%_u*}"
      valid_pkg "$pkg" || continue
      valid_uid "$uid" || continue
      echo "$ts" | grep -qxE '[0-9]{8}_[0-9]{6}' || continue
      parts=$(tr -s ' ' < "$path" | sed 's/^ //; s/ $//')
      tot_files=""
      clean_parts=""
      for p in $parts; do
        case "$p" in
          apk|ce|de|ext|obb|media)
            clean_parts="${clean_parts:+$clean_parts }$p"
            for f in "${BACKUP_DIR}/${noext}_${p}.tar" "${BACKUP_DIR}/${noext}_${p}.tar.gz"; do
              [ -f "$f" ] && tot_files="$tot_files $f"
            done
            ;;
        esac
      done
      META_F="${BACKUP_DIR}/${noext}.meta"
      VER_STR=""
      HAS_SSAID=0
      if [ -f "$META_F" ]; then
        tot_files="$tot_files $META_F"
        VER_STR=$(sed -n 's/^version_name=\(.*\)$/\1/p' "$META_F" | head -n 1 | tr '|' ' ')
        grep -q '^ssaid=.' "$META_F" 2>/dev/null && HAS_SSAID=1
      fi
      [ -f "${BACKUP_DIR}/${noext}.perms" ] && tot_files="$tot_files ${BACKUP_DIR}/${noext}.perms"
      sz=$(du -ch "$path" $tot_files 2>/dev/null | tail -n 1 | awk '{print $1}')
      echo "SET|$pkg|$uid|$ts|$clean_parts|${sz:-0}|$dt|$base|$kind|$VER_STR|$HAS_SSAID"
    done
    ls -lht "$BACKUP_DIR"/*.tar.gz 2>/dev/null | awk '{
      dt = ($6 ~ /^[0-9]{4}-/) ? ($6 " " $7) : ($6 " " $7 " " $8)
      print $NF "|" $5 "|" dt
    }' | while IFS='|' read -r path sz dt; do
      [ -f "$path" ] || continue
      base="${path##*/}"
      echo "$base" | grep -qxE '[A-Za-z0-9._-]+\.tar\.gz' || continue
      case "$base" in
        *_prewipe_*.tar.gz|*_backup_*.tar.gz) continue ;;
      esac
      echo "TAR|$base|$sz|$dt"
    done
    ;;

  delete_backup)
    FILE="$2"
    BASE="${FILE##*/}"
    case "$BASE" in
      *.set)
        echo "$BASE" | grep -qxE '[A-Za-z0-9._-]+\.set' || exit 1
        PREFIX="${BASE%.set}"
        rm -f "$BACKUP_DIR/$BASE" "$BACKUP_DIR/${PREFIX}.perms" "$BACKUP_DIR/${PREFIX}.meta" \
          "$BACKUP_DIR/${PREFIX}_apk.tar" "$BACKUP_DIR/${PREFIX}_apk.tar.gz" \
          "$BACKUP_DIR/${PREFIX}_ce.tar" "$BACKUP_DIR/${PREFIX}_ce.tar.gz" \
          "$BACKUP_DIR/${PREFIX}_de.tar" "$BACKUP_DIR/${PREFIX}_de.tar.gz" \
          "$BACKUP_DIR/${PREFIX}_ext.tar" "$BACKUP_DIR/${PREFIX}_ext.tar.gz" \
          "$BACKUP_DIR/${PREFIX}_obb.tar" "$BACKUP_DIR/${PREFIX}_obb.tar.gz" \
          "$BACKUP_DIR/${PREFIX}_media.tar" "$BACKUP_DIR/${PREFIX}_media.tar.gz"
        dbg "delete_backup set=$BASE"
        ;;
      *.tar.gz)
        echo "$BASE" | grep -qxE '[A-Za-z0-9._-]+\.tar\.gz' || exit 1
        rm -f "$BACKUP_DIR/$BASE"
        dbg "delete_backup tar=$BASE"
        ;;
      *)
        exit 1
        ;;
    esac
    ;;

  logs)
    ls -lht "$LOG_DIR"/*.log 2>/dev/null | awk '{
      dt = ($6 ~ /^[0-9]{4}-/) ? ($6 " " $7) : ($6 " " $7 " " $8)
      print $NF "|" $5 "|" dt
    }' | while IFS='|' read -r path sz dt; do
      [ -f "$path" ] || continue
      base="${path##*/}"
      echo "$base" | grep -qxE '[A-Za-z0-9._-]+\.log' || continue
      echo "$base|$sz|$dt"
    done
    ;;

  read_log)
    FILE="$2"
    BASE="${FILE##*/}"
    echo "$BASE" | grep -qxE '[A-Za-z0-9._-]+\.log' || exit 1
    [ -f "$LOG_DIR/$BASE" ] && tail -n 400 "$LOG_DIR/$BASE"
    ;;

  export_log)
    FILE="$2"
    BASE="${FILE##*/}"
    echo "$BASE" | grep -qxE '[A-Za-z0-9._-]+\.log' || exit 1
    [ -f "$LOG_DIR/$BASE" ] || exit 1
    [ -d /data/media/0/Download ] || exit 1
    OUT_TXT="/data/media/0/Download/user_app_sync_${BASE%.log}.txt"
    cp "$LOG_DIR/$BASE" "$OUT_TXT" || exit 1
    chown media_rw:media_rw "$OUT_TXT" 2>/dev/null
    chmod 0664 "$OUT_TXT" 2>/dev/null
    restorecon -F "$OUT_TXT" >/dev/null 2>&1
    dbg "export_log src=$BASE -> $OUT_TXT"
    echo "$OUT_TXT"
    ;;

  clear_logs)
    rm -f "$LOG_DIR"/*.log "$LOG_DIR"/*.log.old
    dbg "Logs cleared by user"
    ;;

  log_js)
    shift
    dbg "WEBUI: $*"
    ;;

  prep_job)
    ST="IDLE"
    [ -f "$WORK/sync.status" ] && ST=$(cat "$WORK/sync.status" 2>/dev/null)
    if [ -d "$WORK/sync.lock" ]; then
      LOCK_PID=$(cat "$WORK/sync.lock/pid" 2>/dev/null)
      if [ -n "$LOCK_PID" ] && [ -d "/proc/$LOCK_PID" ] \
        && ! grep -q 'State:[[:space:]]*Z' "/proc/$LOCK_PID/status" 2>/dev/null \
        && tr '\0' ' ' 2>/dev/null < "/proc/$LOCK_PID/cmdline" | grep -q 'sync\.sh'; then
        echo "BUSY"
        exit 1
      fi
    fi
    if [ "$ST" = "STARTING" ] && [ -f "$WORK/sync.start_ts" ]; then
      START_TS=$(cat "$WORK/sync.start_ts" 2>/dev/null || echo 0)
      NOW_TS=$(date +%s 2>/dev/null || echo 0)
      if [ $((NOW_TS - START_TS)) -lt 5 ] 2>/dev/null; then
        echo "BUSY"
        exit 1
      fi
    fi
    date +%s > "$WORK/sync.start_ts" 2>/dev/null || : > "$WORK/sync.start_ts"
    echo "STARTING" > "$WORK/sync.status"
    printf 'Launching job...\n' > "$WORK/sync.log"
    echo "OK"
    ;;

  status)
    ST="IDLE"
    [ -f "$WORK/sync.status" ] && ST=$(cat "$WORK/sync.status" 2>/dev/null)
    if [ "$ST" = "STARTING" ]; then
      START_TS=$(cat "$WORK/sync.start_ts" 2>/dev/null || echo 0)
      NOW_TS=$(date +%s 2>/dev/null || echo 0)
      if [ $((NOW_TS - START_TS)) -ge 5 ] 2>/dev/null; then
        echo "FAILED" > "$WORK/sync.status"
        printf '[%s] ERROR: Sync process did not start within 5s.\n' "$(date '+%H:%M:%S')" >> "$WORK/sync.log"
        ST="FAILED"
      else
        ST="RUNNING"
      fi
    elif [ "$ST" = "RUNNING" ]; then
      LOCK_PID=$(cat "$WORK/sync.lock/pid" 2>/dev/null)
      ALIVE=0
      if [ -n "$LOCK_PID" ] && [ -d "/proc/$LOCK_PID" ] \
        && ! grep -q 'State:[[:space:]]*Z' "/proc/$LOCK_PID/status" 2>/dev/null \
        && tr '\0' ' ' 2>/dev/null < "/proc/$LOCK_PID/cmdline" | grep -q 'sync\.sh'; then
        ALIVE=1
      fi
      if [ "$ALIVE" -eq 0 ]; then
        ST_NOW=$(cat "$WORK/sync.status" 2>/dev/null)
        if [ "$ST_NOW" = "RUNNING" ]; then
          rm -rf "$WORK/sync.lock"
          echo "FAILED" > "$WORK/sync.status"
          printf '[%s] ERROR: Sync process ended unexpectedly (reboot or killed). Lock cleared.\n' "$(date '+%H:%M:%S')" >> "$WORK/sync.log"
          ST="FAILED"
        else
          ST="${ST_NOW:-IDLE}"
        fi
      fi
    fi
    echo "STATUS=$ST"
    if [ -f "$WORK/sync.log" ]; then
      echo "---LOG---"
      cat "$WORK/sync.log"
    fi
    ;;

  *)
    dbg "Unknown inspect cmd=$CMD"
    echo "Unknown command" >&2
    exit 1
    ;;
esac