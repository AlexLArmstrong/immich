# Linux port: stack roadmap

The Linux port lives on the fork as a stack of branches. Each branch builds on the previous one, has its own pull
request against it, and keeps Android and iOS behaving as before.

```
main (upstream)
 └─ step 1  fixes that apply to every platform
     └─ step 2  refactors that make room for other platforms (no Linux code)
         └─ step 3  Linux target, one branch per feature
```

Steps 1 and 2 are meant for upstream after review. Step 3 stays on the fork unless the maintainers want a Linux
target (see Discussion #14485).

## Step 1: fixes that apply to every platform

| # | Branch | Change |
|---|---|---|
| 1.1 | `linux/1.1-cast-stop-polling` | Stop the cast media status polling on disconnect; it kept sending `GET_STATUS` while the session closed. Unit test in `test/services/gcast.service_test.dart` |

## Step 2: refactors that make room for other platforms

| # | Branch | Change | Needed by |
|---|---|---|---|
| 2.1 | `linux/2.1-platform-api-factories` | Create every pigeon host API through a factory in `platform.provider.dart`; `main.dart` and `ViewIntentService` constructed them directly | 3.1 |
| 2.3 | `linux/2.3-explicit-api-types` | Explicit interface types for the shared image and network API instances and the file media and biometric providers | 3.2, 3.3, 3.5, 3.7, 3.10 |
| 2.5 | `linux/2.5-explicit-network-platforms` | `NetworkRepository` checks for Android explicitly and throws `UnsupportedError` elsewhere, instead of treating every non-iOS platform as Android | 3.2 |
| 2.4 | `linux/2.4-transfer-headers` | `ApiService.getTransferHeaders(url)` for the uploads and downloads handed to background_downloader | 3.2 |
| 2.6 | `linux/2.6-native-core-thumbhash` | Export `native_core_thumbhash` from the native core package | 3.5 |

2.2 (injecting `BackgroundWorkerBgHostApi`) was dropped: nothing on Linux needs it.

## Step 3: Linux target

| # | Branch | Contents |
|---|---|---|
| 3.1 | `linux/3.1-runner` | GTK runner, desktop entry and icon, `CurrentPlatform.isLinux`, Dart host APIs, app data outside `~/Documents` |
| 3.2 | `linux/3.2-network` | dart:io network client (headers, cookies, client certificates, WebSocket); the app logs in |
| 3.3 | `linux/3.3-remote-images` | Server images with a disk cache |
| 3.4 | `linux/3.4-local-library` | Folders as albums, hashing, inotify watcher, trash via `gio` |
| 3.5 | `linux/3.5-local-thumbnails` | Local thumbnails (Flutter codecs, libmpv) and thumbhash via the native core |
| 3.6 | `linux/3.6-video` | Video playback with media_kit |
| 3.7 | `linux/3.7-downloads` | Downloads into app data, saved to `~/Pictures/Immich` |
| 3.8 | `linux/3.8-plugin-guards` | Notifications, device permissions, home widget, mobile visual density |
| 3.9 | `linux/3.9-background-backup` | Backup while the window is closed, autostart (XDG entry or Background portal) |
| 3.10 | `linux/3.10-locked-folder` | Locked folder unlock with fprintd |
| 3.11 | `linux/3.11-oauth` | OAuth sign-in in a WebKitGTK window |
| 3.12 | `linux/3.12-share-open` | Share through the OpenURI portal, upload files opened with the app |
| 3.13 | `linux/3.13-map` | Map with flutter_map and GeoClue |
| 3.14 | `linux/3.14-ci-packaging` | Linux CI, Flatpak, ARM64 cross-build, dev server script, Linux integration tests |

## Building

- Desktop bundle: `flutter build linux` in `mobile/`, after codegen.
- Flatpak: `mobile/linux/dev/build-flatpak.sh [x86_64|aarch64]`. It uses `flatpak-builder`, or the
  `org.flatpak.Builder` Flatpak where that is not installed (for example on a phone). The build downloads Flutter,
  pub packages and Rust crates, so it is not Flathub-ready.
- ARM64 bundle from an x86_64 machine: `mobile/linux/dev/build-arm64-cross.sh`.
- CI: `.github/workflows/build-linux.yml` runs codegen, then builds the Flatpak on `ubuntu-24.04` and
  `ubuntu-24.04-arm`.

## Integration tests

`integration_test/linux_*_test.dart` run against a real server (`mobile/linux/dev/server-up.sh`), for example
`flutter test integration_test/linux_smoke_test.dart -d linux`. Upstream's integration tests use
`integration_test/test_utils/fake_immich_server.dart`; porting them to it is open.

## Open

- iOS was never built with these changes; unit tests run as Android.
- `vector_map_tiles` is a beta.
- The OAuth window needs webkit2gtk-4.1, which newer GNOME runtimes drop.
- Before publishing a Flatpak from the fork, use its own app ID, name and icon instead of Immich's.
