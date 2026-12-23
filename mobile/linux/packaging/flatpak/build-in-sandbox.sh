#!/usr/bin/env bash
set -euo pipefail

root=$PWD
export HOME=$root/.home
export PUB_CACHE=$root/.pub-cache
export CARGO_HOME=$root/.cargo
export RUSTUP_HOME=$root/.rustup
mkdir -p "$HOME"

rust_channel=$(sed -n 's/^channel = "\(.*\)"/\1/p' "$root/native/crates/native_core_ffi/rust-toolchain.toml")
if [ ! -x "$CARGO_HOME/bin/rustup" ]; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal --default-toolchain none
fi
export PATH=$CARGO_HOME/bin:$PATH
rustup toolchain install "$rust_channel" --profile minimal
export RUSTUP_TOOLCHAIN=$rust_channel

if [ ! -x "$root/.flutter/bin/flutter" ]; then
  git clone --depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git "$root/.flutter"
fi
export PATH=$root/.flutter/bin:$PATH
flutter config --no-analytics --no-cli-animations >/dev/null
flutter --disable-analytics >/dev/null

cd "$root/mobile"
flutter pub get
flutter build linux --release

bundle=$(ls -d build/linux/*/release/bundle)
mkdir -p /app/immich /app/bin
cp -a "$bundle/." /app/immich/
ln -sf /app/immich/immich_mobile /app/bin/immich_mobile

install -Dm644 linux/packaging/app.alextran.immich.desktop /app/share/applications/app.alextran.immich.desktop
install -Dm644 linux/packaging/app.alextran.immich.svg /app/share/icons/hicolor/scalable/apps/app.alextran.immich.svg
install -Dm644 linux/packaging/app.alextran.immich.metainfo.xml /app/share/metainfo/app.alextran.immich.metainfo.xml
