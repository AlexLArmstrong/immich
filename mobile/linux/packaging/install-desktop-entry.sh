#!/usr/bin/env bash
# Registers a built Linux bundle with the desktop: launcher entry, icon and "Open with" for photos and videos.
#
#   mobile/linux/packaging/install-desktop-entry.sh [bundle-dir]   (default: mobile/build/linux/x64/release/bundle)
#   mobile/linux/packaging/install-desktop-entry.sh --remove
#
# Installs for the current user only, into ~/.local/share.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
id=app.alextran.immich
desktop=$data/applications/$id.desktop
icon=$data/icons/hicolor/scalable/apps/$id.svg

if [ "${1:-}" = "--remove" ]; then
  rm -f "$desktop" "$icon"
  update-desktop-database "$data/applications" 2>/dev/null || true
  echo "Removed the Immich desktop entry"
  exit 0
fi

bundle=$(cd "${1:-$here/../../build/linux/x64/release/bundle}" && pwd)
[ -x "$bundle/immich_mobile" ] || { echo "No immich_mobile in $bundle; build with: flutter build linux --release" >&2; exit 1; }

mkdir -p "$(dirname "$desktop")" "$(dirname "$icon")"
src=$here; [ -f "$bundle/share/applications/$id.desktop" ] && src=$bundle/share
sed "s|^Exec=immich_mobile|Exec=\"$bundle/immich_mobile\"|" "$(find "$src" -name "$id.desktop" | head -1)" > "$desktop"
cp "$(find "$src" -name "$id.svg" | head -1)" "$icon"
update-desktop-database "$data/applications" 2>/dev/null || true
gtk-update-icon-cache -q -t "$data/icons/hicolor" 2>/dev/null || true
echo "Installed $desktop for $bundle"
