#!/usr/bin/env bash
set -euo pipefail

repo=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
arch=${1:-$(uname -m)}
work=${IMMICH_FLATPAK_WORK:-$HOME/.cache/immich-flatpak}
app_id=app.alextran.immich
manifest_dir=$repo/mobile/linux/packaging/flatpak
out=${IMMICH_FLATPAK_OUT:-$repo/mobile/build/flatpak}

for tool in flatpak git tar; do
  command -v "$tool" >/dev/null || { echo "Missing $tool" >&2; exit 1; }
done

if command -v flatpak-builder >/dev/null; then
  builder=(flatpak-builder)
  export FLATPAK_USER_DIR=$work/installation
elif flatpak info --user org.flatpak.Builder >/dev/null 2>&1; then
  builder=(flatpak run org.flatpak.Builder)
else
  echo "Missing flatpak-builder; install it, or run: flatpak install --user flathub org.flatpak.Builder" >&2
  exit 1
fi

mkdir -p "${FLATPAK_USER_DIR:-$work}" "$out"
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo

stage=$work/stage
rm -rf "$stage"
mkdir -p "$stage/src"
cp "$manifest_dir/$app_id.yml" "$stage/"
(
  cd "$repo"
  {
    git ls-files --cached --others --exclude-standard -- mobile native
    git ls-files --others --ignored --exclude-standard -- \
      mobile/lib mobile/generated mobile/packages native/native_core/lib
  } | grep -Ev '(^|/)(build|\.dart_tool|target|ephemeral|\.flutter-plugins[^/]*)(/|$)' \
    | sort -u | while IFS= read -r f; do [ -f "$f" ] && printf '%s\n' "$f"; done \
    | tar -cf - -T - | tar -xf - -C "$stage/src"
)

"${builder[@]}" \
  --user \
  --arch="$arch" \
  --install-deps-from=flathub \
  --force-clean \
  --ccache \
  --disable-rofiles-fuse \
  --state-dir="$work/state" \
  --repo="$work/repo" \
  "$work/build-$arch" \
  "$stage/$app_id.yml"

bundle=$out/immich-linux-$arch.flatpak
flatpak build-bundle --arch="$arch" --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo \
  "$work/repo" "$bundle" "$app_id"

echo "Bundle: $bundle"
echo "Install: flatpak install --user $bundle"
