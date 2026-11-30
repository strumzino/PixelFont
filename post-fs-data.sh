#!/system/bin/sh
# Runs before zygote starts: bind-mount the chosen font over the system UI fonts.
MODDIR=${0%/*}
sh "$MODDIR/pixelfont.sh" boot-mount >/dev/null 2>&1
