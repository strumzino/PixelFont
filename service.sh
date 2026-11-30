#!/system/bin/sh
# Boot finished successfully: clear the boot-loop guard counter.
MODDIR=${0%/*}
until [ "$(getprop sys.boot_completed)" = "1" ]; do sleep 2; done
sh "$MODDIR/pixelfont.sh" boot-done >/dev/null 2>&1
