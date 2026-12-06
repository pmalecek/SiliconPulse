#!/bin/zsh
# Sestaví aplikaci a zabalí ji do instalačního obrazu build/SiliconPulse.dmg
# (okno s ikonou aplikace a zástupcem složky Aplikace pro přetažení).
set -e
cd "$(dirname "$0")"
./build.sh

STAGE="build/dmg"
DMG="build/SiliconPulse.dmg"
rm -rf "$STAGE" "$DMG" build/rw.dmg
mkdir -p "$STAGE"
cp -R build/SiliconPulse.app "$STAGE/"
ln -s /Applications "$STAGE/Aplikace"

# Zapisovatelný obraz → rozvržení okna ve Finderu → komprimovaný obraz
hdiutil create -volname "SiliconPulse" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov build/rw.dmg >/dev/null
ATTACH=$(hdiutil attach -readwrite -noverify -noautoopen build/rw.dmg | grep Apple_HFS)
DEV=$(echo "$ATTACH" | awk '{print $1}')
MNT=$(echo "$ATTACH" | sed -E 's|.*(/Volumes/.*)$|\1|')
VOL=$(basename "$MNT")
sleep 2  # Finder potřebuje chvíli, než nový disk uvidí
osascript <<APPLESCRIPT || echo "(rozvržení okna přeskočeno)"
tell application "Finder"
  tell disk "$VOL"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 200, 720, 520}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set position of item "SiliconPulse.app" of container window to {130, 150}
    set position of item "Aplikace" of container window to {390, 150}
    update without registering applications
    delay 1
    close
  end tell
end tell
APPLESCRIPT
sync
hdiutil detach "$DEV" -quiet
hdiutil convert build/rw.dmg -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
rm -rf build/rw.dmg "$STAGE"
echo "Instalátor: $PWD/$DMG"
