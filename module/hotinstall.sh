#!/system/bin/sh
export PATH="/system/bin:/system/xbin:/vendor/bin:/data/adb/ksu/bin:$PATH"

MODDIR=$(cd "${0%/*}" 2>/dev/null && pwd)
WORK="/data/adb/user_app_sync_work"
LOG="/data/adb/user_app_sync_logs/install.log"
mkdir -p /data/adb/user_app_sync_backups "$WORK" /data/adb/user_app_sync_logs
chmod 0700 /data/adb/user_app_sync_backups "$WORK" /data/adb/user_app_sync_logs 2>/dev/null

if [ -d "$WORK/sync.lock" ]; then
  OLD_PID=$(cat "$WORK/sync.lock/pid" 2>/dev/null)
  if [ -n "$OLD_PID" ] && [ -d "/proc/$OLD_PID" ] \
    && ! grep -q 'State:[[:space:]]*Z' "/proc/$OLD_PID/status" 2>/dev/null \
    && tr '\0' ' ' 2>/dev/null < "/proc/$OLD_PID/cmdline" | grep -q 'sync\.sh'; then
    echo "ERROR: sync.sh (PID $OLD_PID) is currently running. Retry hotinstall after it finishes." >&2
    exit 1
  fi
fi

case "$MODDIR" in
  */modules_update/user_app_sync)
    LIVE_DIR="${MODDIR%/modules_update/user_app_sync}/modules/user_app_sync"
    mkdir -p "${LIVE_DIR%/*}"
    rm -rf "$LIVE_DIR"
    cp -a "$MODDIR" "$LIVE_DIR" || exit 1
    rm -f "$LIVE_DIR/update" "$LIVE_DIR/remove" "$LIVE_DIR/disable"
    rm -rf "$MODDIR"
    MODDIR="$LIVE_DIR"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] MANUAL_HOT_PROMOTE -> $MODDIR" >> "$LOG"
    echo "Promoted live to $MODDIR (no reboot needed). Reopen Modules tab in manager."
    ;;
  *)
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] NATIVE_HOT_INSTALL -> $MODDIR" >> "$LOG"
    ;;
esac

chmod 0755 "$MODDIR/customize.sh" "$MODDIR/hotinstall.sh" "$MODDIR/uninstall.sh" "$MODDIR/scripts/"*.sh 2>/dev/null
if [ -d "$MODDIR/bin" ]; then
  find "$MODDIR/bin" -type d -exec chmod 0755 {} + 2>/dev/null || true
  find "$MODDIR/bin" -type f -exec chmod 0755 {} + 2>/dev/null || true
fi
find "$MODDIR/webroot" -type d -exec chmod 0755 {} + 2>/dev/null
find "$MODDIR/webroot" -type f -exec chmod 0644 {} + 2>/dev/null
chmod 0755 "$MODDIR/scripts" 2>/dev/null
chmod 0644 "$MODDIR/module.prop" 2>/dev/null
restorecon -RF "$MODDIR" >/dev/null 2>&1 || true
chmod 0600 "$LOG" 2>/dev/null
exit 0