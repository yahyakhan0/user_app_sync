#!/system/bin/sh
PID=$(cat /data/adb/user_app_sync_work/sync.lock/pid 2>/dev/null)
if [ -n "$PID" ] && [ -d "/proc/$PID" ] \
  && ! grep -q 'State:[[:space:]]*Z' "/proc/$PID/status" 2>/dev/null \
  && tr '\0' ' ' 2>/dev/null < "/proc/$PID/cmdline" | grep -q 'sync\.sh'; then
  ui_print "- A sync job is running: update applies on next (soft) reboot."
elif [ "$KSU_HAS_HOT_INSTALL" = "true" ]; then
  export MODULE_HOT_INSTALL_REQUEST=true
  export MODULE_HOT_RUN_SCRIPT=hotinstall.sh
  ui_print "- Using KernelSU native hot install."
else
  # No native hot install: swap in a live copy. The installer flags "update" AFTER
  # this script returns (hiding the WebUI button), so clear it once the installer exits.
  LIVE=/data/adb/modules/user_app_sync
  WORK=/data/adb/user_app_sync_work
  rm -rf "$WORK/hot_new" "$WORK/hot_old"
  mkdir -p "$WORK" "${LIVE%/*}"
  if cp -a "$MODPATH" "$WORK/hot_new" \
    && { [ ! -d "$LIVE" ] || mv "$LIVE" "$WORK/hot_old"; } \
    && mv "$WORK/hot_new" "$LIVE" && sh "$LIVE/hotinstall.sh"; then
    rm -rf "$WORK/hot_old"
    INSTALLER=$PPID
    (
      trap '' HUP
      n=0
      while [ -d "/proc/$INSTALLER" ] && [ "$n" -lt 120 ]; do sleep 1; n=$((n + 1)); done
      rm -f "$LIVE/update"
    ) </dev/null >/dev/null 2>&1 &
    ui_print "- Live now. Close this screen and refresh Modules."
  else
    [ -d "$LIVE" ] || mv "$WORK/hot_old" "$LIVE" 2>/dev/null
    ui_print "- Live copy failed: soft reboot to apply."
  fi
fi
