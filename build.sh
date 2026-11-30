#!/bin/sh
# Builds the flashable module zip: out/PixelFont.zip
set -e
cd "$(dirname "$0")"
mkdir -p out
rm -f out/PixelFont.zip
zip -r9 out/PixelFont.zip \
  META-INF module.prop customize.sh post-fs-data.sh post-mount.sh service.sh action.sh uninstall.sh pixelfont.sh webroot \
  -x '*.DS_Store'
echo "Built out/PixelFont.zip"
