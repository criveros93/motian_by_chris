#!/bin/zsh
# Genera resources/AppIcon.icns a partir de resources/logos/Motian-logo.png
set -e
cd "${0:A:h}/.."
SET=$(mktemp -d)/AppIcon.iconset
mkdir $SET
for s in 16 32 128 256 512; do
  sips -z $s $s resources/logos/Motian-logo.png --out $SET/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) resources/logos/Motian-logo.png --out $SET/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns $SET -o resources/AppIcon.icns
