import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

class LinuxAutostart {
  static final _log = Logger('LinuxAutostart');
  static final instance = LinuxAutostart._();

  StreamSubscription<bool>? _backupEnabled;

  LinuxAutostart._();

  static File get entry {
    final configHome = Platform.environment['XDG_CONFIG_HOME'];
    final base = configHome != null && configHome.isNotEmpty
        ? configHome
        : p.join(Platform.environment['HOME']!, '.config');
    return File(p.join(base, 'autostart', 'app.alextran.immich.desktop'));
  }

  Future<void> start() async {
    if (!CurrentPlatform.isLinux || _backupEnabled != null) {
      return;
    }
    final settings = SettingsRepository.instance;
    _backupEnabled = settings.watchConfig().map((config) => config.backup.enabled).distinct().listen(_apply);
  }

  Future<void> stop() async {
    await _backupEnabled?.cancel();
    _backupEnabled = null;
  }

  static bool get isSandboxed => File('/.flatpak-info').existsSync();

  Future<void> _apply(bool backupEnabled) async {
    if (isSandboxed) {
      return _requestBackground(backupEnabled);
    }
    final file = entry;
    try {
      if (!backupEnabled) {
        if (file.existsSync()) {
          await file.delete();
          _log.info('Removed the autostart entry, backup is off');
        }
        return;
      }
      final content = _entryFor(Platform.resolvedExecutable);
      if (file.existsSync() && await file.readAsString() == content) {
        return;
      }
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      _log.info('Wrote the autostart entry ${file.path}');
    } on FileSystemException catch (e) {
      _log.warning('Could not update the autostart entry', e);
    }
  }

  Future<void> _requestBackground(bool autostart) async {
    final client = DBusClient.session();
    try {
      final portal = DBusRemoteObject(
        client,
        name: 'org.freedesktop.portal.Desktop',
        path: DBusObjectPath('/org/freedesktop/portal/desktop'),
      );
      await portal.callMethod('org.freedesktop.portal.Background', 'RequestBackground', [
        const DBusString(''),
        DBusDict.stringVariant({
          'reason': const DBusString('Back up new photos and videos'),
          'autostart': DBusBoolean(autostart),
          'commandline': DBusArray.string(['immich_mobile', '--background']),
          'dbus-activatable': const DBusBoolean(false),
        }),
      ], replySignature: DBusSignature('o'));
      _log.info('Asked the background portal to ${autostart ? 'start' : 'no longer start'} Immich at login');
    } on DBusMethodResponseException catch (e) {
      _log.warning('The background portal is not available', e);
    } finally {
      await client.close();
    }
  }

  static String _entryFor(String executable) {
    final quoted = executable.replaceAllMapped(RegExp(r'["`$\\]'), (m) => '\\${m[0]}');
    return '[Desktop Entry]\n'
        'Type=Application\n'
        'Name=Immich\n'
        'Comment=Backs up new photos and videos\n'
        'Exec="$quoted" --background\n'
        'Icon=app.alextran.immich\n'
        'NoDisplay=true\n'
        'X-GNOME-Autostart-enabled=true\n';
  }
}
