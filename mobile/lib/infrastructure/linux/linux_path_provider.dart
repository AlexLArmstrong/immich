import 'dart:io';

import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

void registerLinuxPathProvider() {
  if (!CurrentPlatform.isLinux) {
    return;
  }
  _checkXdgUserDir();
  if (PathProviderPlatform.instance is _LinuxPathProvider) {
    return;
  }
  PathProviderPlatform.instance = _LinuxPathProvider(PathProviderPlatform.instance);
}

void _checkXdgUserDir() {
  try {
    Process.runSync('xdg-user-dir', ['DOCUMENTS']);
  } on ProcessException {
    throw StateError(
      "The 'xdg-user-dir' program was not found. Install your distribution's xdg-user-dirs package "
      '(for example: sudo dnf install xdg-user-dirs, or sudo apt install xdg-user-dirs) and start Immich again.',
    );
  }
}

class _LinuxPathProvider extends PathProviderPlatform {
  final PathProviderPlatform _inner;

  _LinuxPathProvider(this._inner);

  @override
  Future<String?> getApplicationDocumentsPath() => _inner.getApplicationSupportPath();

  @override
  Future<String?> getTemporaryPath() => _inner.getTemporaryPath();

  @override
  Future<String?> getApplicationSupportPath() => _inner.getApplicationSupportPath();

  @override
  Future<String?> getLibraryPath() => _inner.getLibraryPath();

  @override
  Future<String?> getApplicationCachePath() => _inner.getApplicationCachePath();

  @override
  Future<String?> getExternalStoragePath() => _inner.getExternalStoragePath();

  @override
  Future<List<String>?> getExternalCachePaths() => _inner.getExternalCachePaths();

  @override
  Future<List<String>?> getExternalStoragePaths({StorageDirectory? type}) => _inner.getExternalStoragePaths(type: type);

  @override
  Future<String?> getDownloadsPath() => _inner.getDownloadsPath();
}
