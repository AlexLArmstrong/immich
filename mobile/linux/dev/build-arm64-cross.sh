#!/usr/bin/env bash
# Cross-builds the Linux arm64 release bundle on a Fedora x86_64 host, without containers or root.
# Needs: dnf, rpm2cpio, cpio, clang, cmake, ninja, pkg-config, rustup, and qemu-user-static registered for aarch64
# (Fedora: `sudo dnf install qemu-user-static`), because Flutter only ships gen_snapshot for arm64 as an arm64 binary.
#
# flutter_tools refuses x64 -> arm64 Linux builds outright, so this works on a private copy of the Flutter SDK
# with that check made opt-in. The user's Flutter SDK, ~/.cargo/config.toml and the system are never changed.
#
# Usage: build-arm64-cross.sh [extra flutter build args, e.g. -t integration_test/linux_smoke_test.dart]
# Output: mobile/build/linux/arm64/release/bundle
set -euo pipefail

MOBILE=$(cd "$(dirname "$0")/../.." && pwd)
WORK=${IMMICH_ARM64_WORK:-$HOME/.cache/immich-linux-arm64}
FLUTTER_HOST=$(dirname "$(dirname "$(readlink -f "$(command -v flutter)")")")
SYSROOT=$WORK/sysroot
SDK=$WORK/flutter
TOOLS=$WORK/bin
SANDBOX_HOME=$WORK/home

PACKAGES=(gcc gcc-c++ glibc-devel libstdc++-devel gtk3-devel webkit2gtk4.1-devel libsoup3-devel libsecret-devel
  jsoncpp-devel mpv-devel libepoxy-devel)

if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
  echo "No arm64 emulation registered. Install it with: sudo dnf install qemu-user-static" >&2
  exit 1
fi
mkdir -p "$WORK"

if [ ! -e "$SYSROOT/.complete" ]; then
  echo "Building the arm64 sysroot in $SYSROOT"
  mkdir -p "$WORK/rpms"
  dnf download --forcearch=aarch64 --arch=aarch64 --arch=noarch --resolve --alldeps --destdir="$WORK/rpms" "${PACKAGES[@]}"
  rm -rf "$SYSROOT" "$WORK/unpack"
  mkdir -p "$SYSROOT/usr/lib64"
  for rpm in "$WORK"/rpms/*.rpm; do
    mkdir "$WORK/unpack"
    (cd "$WORK/unpack" && rpm2cpio "$rpm" | cpio -idm --quiet --no-absolute-filenames 2>/dev/null) || true
    chmod -R u+w "$WORK/unpack"
    if [ -d "$WORK/unpack/lib64" ] && [ ! -L "$WORK/unpack/lib64" ]; then
      cp -a "$WORK/unpack/lib64/." "$SYSROOT/usr/lib64/"
      rm -rf "$WORK/unpack/lib64"
    fi
    cp -a --remove-destination "$WORK/unpack/." "$SYSROOT/" 2>/dev/null || true
    rm -rf "$WORK/unpack"
  done
  while IFS= read -r link; do
    target=$(readlink "$link")
    ln -sfn "$(realpath -m --relative-to="$(dirname "$link")" "$SYSROOT$target")" "$link"
  done < <(find "$SYSROOT" -type l -lname '/*')
  touch "$SYSROOT/.complete"
fi

if [ ! -x "$WORK/lld/usr/bin/ld.lld" ]; then
  echo "Unpacking lld (the toolbox's clang has no aarch64-capable linker)"
  rm -rf "$WORK/lld" "$WORK/lld-rpms"
  mkdir -p "$WORK/lld" "$WORK/lld-rpms"
  (cd "$WORK/lld-rpms" && dnf download --arch=x86_64 lld lld-libs)
  for rpm in "$WORK"/lld-rpms/*.rpm; do (cd "$WORK/lld" && rpm2cpio "$rpm" | cpio -idm --quiet); done
fi

mkdir -p "$TOOLS"
cat >"$TOOLS/ld.lld" <<EOF
#!/bin/sh
LD_LIBRARY_PATH=$WORK/lld/usr/lib64\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH} exec $WORK/lld/usr/bin/ld.lld "\$@"
EOF
for pair in clang:clang clang++:clang++ aarch64-linux-gnu-gcc:clang aarch64-linux-gnu-g++:clang++; do
  cat >"$TOOLS/${pair%%:*}" <<EOF
#!/bin/sh
exec /usr/bin/${pair##*:} --target=aarch64-linux-gnu --sysroot=$SYSROOT --ld-path=$TOOLS/ld.lld -Wno-unused-command-line-argument "\$@"
EOF
done
chmod +x "$TOOLS"/*

if [ ! -e "$SDK/.patched" ]; then
  echo "Copying the Flutter SDK from $FLUTTER_HOST"
  rm -rf "$SDK"
  cp -a --reflink=auto "$FLUTTER_HOST" "$SDK"
  python3 - "$SDK/packages/flutter_tools/lib/src/commands/build_linux.dart" <<'EOF'
import sys
path = sys.argv[1]
source = open(path).read()
check = """        targetPlatform == TargetPlatform.linux_arm64) {"""
assert check in source, 'flutter_tools changed: update build-arm64-cross.sh'
source = source.replace(check, """        targetPlatform == TargetPlatform.linux_arm64 &&
        !globals.platform.environment.containsKey('FLUTTER_ALLOW_ARM64_CROSS_BUILD')) {""")
open(path, 'w').write(source)
EOF
  rm -f "$SDK/bin/cache/flutter_tools.stamp" "$SDK/bin/cache/flutter_tools.snapshot"
  touch "$SDK/.patched"
fi

ENGINE=$(cat "$SDK/bin/cache/engine.stamp" 2>/dev/null || cat "$SDK/bin/internal/engine.version")
ARTIFACTS=$SDK/bin/cache/artifacts/engine/linux-arm64-release
if [ ! -x "$ARTIFACTS/gen_snapshot" ]; then
  echo "Downloading the Flutter linux-arm64 release engine $ENGINE"
  mkdir -p "$ARTIFACTS" "$WORK/dl"
  curl -fL -o "$WORK/dl/flutter-gtk.zip" \
    "https://storage.googleapis.com/flutter_infra_release/flutter/$ENGINE/linux-arm64-release/linux-arm64-flutter-gtk.zip"
  (cd "$ARTIFACTS" && unzip -oq "$WORK/dl/flutter-gtk.zip")
fi
COMMON=$SDK/bin/cache/artifacts/engine/linux-arm64
if [ ! -e "$COMMON/icudtl.dat" ]; then
  mkdir -p "$COMMON" "$WORK/dl"
  curl -fL -o "$WORK/dl/artifacts.zip" \
    "https://storage.googleapis.com/flutter_infra_release/flutter/$ENGINE/linux-arm64/artifacts.zip"
  (cd "$COMMON" && unzip -oq "$WORK/dl/artifacts.zip" icudtl.dat)
fi

mkdir -p "$SANDBOX_HOME/.cargo" "$SANDBOX_HOME/.config"
for dir in .pub-cache .rustup .dart-tool .flutter; do
  [ -e "$HOME/$dir" ] && ln -sfn "$HOME/$dir" "$SANDBOX_HOME/$dir"
done
for dir in bin registry git; do
  [ -e "$HOME/.cargo/$dir" ] && ln -sfn "$HOME/.cargo/$dir" "$SANDBOX_HOME/.cargo/$dir"
done
cat >"$SANDBOX_HOME/.cargo/config.toml" <<EOF
[target.aarch64-unknown-linux-gnu]
linker = "$TOOLS/aarch64-linux-gnu-gcc"
EOF

cd "$MOBILE"
PUB_CACHE=${PUB_CACHE:-$HOME/.pub-cache} \
  HOME=$SANDBOX_HOME \
  PATH=$TOOLS:$SDK/bin:$HOME/.cargo/bin:/usr/bin:/bin \
  PKG_CONFIG_SYSROOT_DIR=$SYSROOT \
  PKG_CONFIG_LIBDIR=$SYSROOT/usr/lib64/pkgconfig:$SYSROOT/usr/share/pkgconfig \
  QEMU_LD_PREFIX=$SYSROOT \
  FLUTTER_ALLOW_ARM64_CROSS_BUILD=1 \
  flutter build linux --release --target-platform linux-arm64 --target-sysroot "$SYSROOT" "$@"
flutter pub get >/dev/null

echo "Bundle: $MOBILE/build/linux/arm64/release/bundle (copy the whole folder to the device and run ./immich_mobile)"
echo "To try it here under qemu:"
echo "  QEMU_LD_PREFIX=$SYSROOT LD_LIBRARY_PATH=$SYSROOT/usr/lib64/pipewire-0.3/jack:$SYSROOT/usr/lib64/samba \\"
echo "    $MOBILE/build/linux/arm64/release/bundle/immich_mobile"
