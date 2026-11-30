#!/system/bin/sh
# KernelSU / APatch: runs after all modules are mounted, still before zygote.
# Re-applies any font that another module's overlay mount hid.
MODDIR=${0%/*}
sh "$MODDIR/pixelfont.sh" boot-remount >/dev/null 2>&1
