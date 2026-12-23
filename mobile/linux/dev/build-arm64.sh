#!/usr/bin/env bash
# Builds the Linux arm64 release bundle into mobile/build/linux-arm64/bundle.
# Run on the host with podman (or docker). On x86_64 it runs the arm64 image under qemu-user, which Fedora sets up
# with `sudo dnf install qemu-user-static`; expect the first build to take a long time (Rust and Flutter both
# compile emulated). Caches persist in named volumes, so later builds are much faster.
#
# The generated Dart (OpenAPI client, build_runner, pigeon, translations, ffigen bindings) must already exist in the
# checkout: it is platform independent, so generate it once on the host.
set -euo pipefail

MOBILE=$(cd "$(dirname "$0")/../.." && pwd)
REPO=$(cd "$MOBILE/.." && pwd)
OUT="$MOBILE/build/linux-arm64"
IMAGE=immich-linux-arm64-builder
ENGINE=${CONTAINER_ENGINE:-$(command -v podman || command -v docker)}
MODE=${1:-release}

if [ "$(uname -m)" != aarch64 ] && [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
  echo "No arm64 emulation registered. Install it with: sudo dnf install qemu-user-static" >&2
  exit 1
fi

"$ENGINE" build --platform linux/arm64 -t "$IMAGE" -f "$MOBILE/linux/dev/Containerfile.arm64" "$MOBILE/linux/dev"

mkdir -p "$OUT"
# The checkout is mounted read-only and copied in, so the container's pub get and build don't overwrite the host's
# .dart_tool (absolute paths) or build/ directories.
"$ENGINE" run --rm --platform linux/arm64 \
  --userns=keep-id \
  -v "$REPO:/src:ro,z" \
  -v "$OUT:/out:z" \
  -v immich-arm64-pub-cache:/home/builder/.pub-cache \
  -v immich-arm64-cargo:/home/builder/.cargo/registry \
  -v immich-arm64-rustup:/home/builder/.rustup \
  -v immich-arm64-work:/work \
  "$IMAGE" bash -euo pipefail -c "
    rsync -a --delete \
      --exclude .git --exclude node_modules --exclude 'mobile/build' --exclude '.dart_tool' \
      --exclude 'native/target' --exclude 'mobile/android' --exclude 'mobile/ios' \
      --exclude 'server' --exclude 'web' --exclude 'e2e' --exclude 'docs' \
      /src/ /work/immich/
    cd /work/immich/mobile
    flutter pub get
    flutter build linux --$MODE
    rm -rf /out/bundle
    cp -a build/linux/arm64/$MODE/bundle /out/bundle
    file /out/bundle/immich_mobile
  "

echo "Bundle: $OUT/bundle (copy the whole folder to the device and run ./immich_mobile)"
