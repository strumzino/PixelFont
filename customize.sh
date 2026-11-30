#!/system/bin/sh
# Runs inside the root manager's installer (Magisk / KernelSU / APatch).
SKIPUNZIP=0

ui_print "- PixelFont"
ui_print "  Device : $(getprop ro.product.model) ($(getprop ro.product.device))"
ui_print "  Android: $(getprop ro.build.version.release) (API $API)"

if [ "$API" -lt 26 ]; then
  abort "! Android 8.0 or newer is required"
fi

if [ "$KSU" = "true" ]; then
  ui_print "  Root   : KernelSU $KSU_VER_CODE"
elif [ "$APATCH" = "true" ]; then
  ui_print "  Root   : APatch $APATCH_VER_CODE"
else
  ui_print "  Root   : Magisk $MAGISK_VER_CODE"
fi

# Keep the font library and the active font across module updates
mkdir -p /data/adb/pixelfont/library
# Make sure an update never boots into a half-applied state
echo 0 > /data/adb/pixelfont/bootcount

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/pixelfont.sh" 0 0 0755
for s in post-fs-data.sh post-mount.sh service.sh action.sh uninstall.sh; do
  [ -f "$MODPATH/$s" ] && set_perm "$MODPATH/$s" 0 0 0755
done

ui_print ""
ui_print "- How to use"
if [ "$KSU" = "true" ] || [ "$APATCH" = "true" ]; then
  ui_print "  Open the module's WebUI from your root manager."
else
  ui_print "  Magisk has no built-in WebUI. Tap the module's"
  ui_print "  Action button to open it in 'WebUI X' or"
  ui_print "  'KSUWebUIStandalone' (install one of those apps)."
fi
ui_print "  Search Dafont, tap a font, then reboot."
ui_print "  'Reset to default' brings back the stock font."
