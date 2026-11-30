#!/system/bin/sh
# "Action" button in Magisk / KernelSU / APatch.
# Opens the WebUI in a standalone WebUI app if one is installed (needed on Magisk),
# otherwise prints the current status.
MODDIR=${0%/*}
MODID=pixelfont

if pm path io.github.a13e300.ksuwebui >/dev/null 2>&1; then
  echo "- Opening WebUI in KSUWebUIStandalone"
  am start -n "io.github.a13e300.ksuwebui/.WebUIActivity" -e id "$MODID" >/dev/null 2>&1 && exit 0
fi
if pm path com.dergoogler.mmrl.wx >/dev/null 2>&1; then
  echo "- Opening WebUI in WebUI X"
  am start -n "com.dergoogler.mmrl.wx/.ui.activity.webui.WebUIActivity" -e MOD_ID "$MODID" >/dev/null 2>&1 && exit 0
fi

STATUS=$(sh "$MODDIR/pixelfont.sh" status)
ACTIVE=$(echo "$STATUS" | sed -n 's/.*"activeName":"\([^"]*\)".*/\1/p')
echo "PixelFont"
echo "  Current font: ${ACTIVE:-stock}"
echo ""
echo "No WebUI app found. On Magisk, install 'WebUI X' (MMRL)"
echo "or 'KSUWebUIStandalone' and press Action again."
echo ""
echo "Command line (as root):"
echo "  sh $MODDIR/pixelfont.sh help"
echo ""
echo "Opening dafont.com in your browser..."
sh "$MODDIR/pixelfont.sh" open "https://www.dafont.com/" >/dev/null 2>&1
sleep 3
