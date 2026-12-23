import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';
import 'package:url_launcher/url_launcher.dart';

class LinuxSharePlatform extends SharePlatform {
  static final _log = Logger('LinuxSharePlatform');

  static const _portal = 'org.freedesktop.portal.Desktop';
  static const _portalPath = '/org/freedesktop/portal/desktop';
  static const _openUri = 'org.freedesktop.portal.OpenURI';
  static const _request = 'org.freedesktop.portal.Request';

  static DBusRemoteObject? _pendingRequest;

  static Completer<int>? _closed;

  static void register() {
    if (CurrentPlatform.isLinux) {
      SharePlatform.instance = LinuxSharePlatform();
    }
  }

  @override
  Future<ShareResult> share(String text, {String? subject, Rect? sharePositionOrigin}) async {
    final uri = Uri(
      scheme: 'mailto',
      query: {
        'subject': ?subject,
        'body': text,
      }.entries.map((e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}').join('&'),
    );
    if (!await launchUrl(uri)) {
      throw Exception('Failed to launch $uri');
    }
    return ShareResult.unavailable;
  }

  @override
  Future<ShareResult> shareUri(Uri uri, {Rect? sharePositionOrigin}) async {
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      throw Exception('Failed to launch $uri');
    }
    return ShareResult.unavailable;
  }

  @override
  Future<ShareResult> shareXFiles(
    List<XFile> files, {
    String? subject,
    String? text,
    Rect? sharePositionOrigin,
    List<String>? fileNameOverrides,
  }) async {
    if (files.isEmpty) {
      return ShareResult.unavailable;
    }
    final staged = await _stage(files, fileNameOverrides);
    return _open(staged.first, folder: staged.length > 1);
  }

  @visibleForTesting
  static Future<bool> cancelPendingShare() async {
    final request = _pendingRequest;
    if (request == null) {
      return false;
    }
    await request.callMethod(_request, 'Close', [], replySignature: DBusSignature(''));
    _closed?.complete(1);
    return true;
  }

  static Future<List<File>> _stage(List<XFile> files, List<String>? names) async {
    final directory = Directory(p.join((await getApplicationCacheDirectory()).path, 'shared'));
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
    await directory.create(recursive: true);
    final staged = <File>[];
    for (var i = 0; i < files.length; i++) {
      final name = names != null && i < names.length ? names[i] : p.basename(files[i].path);
      var target = p.join(directory.path, name);
      for (var n = 1; File(target).existsSync(); n++) {
        target = p.join(directory.path, '${p.basenameWithoutExtension(name)} ($n)${p.extension(name)}');
      }
      await files[i].saveTo(target);
      staged.add(File(target));
    }
    return staged;
  }

  static Future<ShareResult> _open(File file, {required bool folder}) async {
    final client = DBusClient.session();
    final handle = await file.open();
    try {
      await client.ping();
      final token = 'immich_share_${DateTime.now().microsecondsSinceEpoch}';
      final sender = client.uniqueName.substring(1).replaceAll('.', '_');
      final requestPath = DBusObjectPath('/org/freedesktop/portal/desktop/request/$sender/$token');
      Future<DBusSignal> responseAt(DBusObjectPath path) {
        _pendingRequest = DBusRemoteObject(client, name: _portal, path: path);
        return DBusSignalStream(client, interface: _request, name: 'Response', path: path).first;
      }

      var response = responseAt(requestPath);
      final reply = await client.callMethod(
        destination: _portal,
        path: DBusObjectPath(_portalPath),
        interface: _openUri,
        name: folder ? 'OpenDirectory' : 'OpenFile',
        values: [
          const DBusString(''),
          DBusUnixFd(ResourceHandle.fromFile(handle)),
          DBusDict.stringVariant({'handle_token': DBusString(token), if (!folder) 'ask': const DBusBoolean(true)}),
        ],
        replySignature: DBusSignature('o'),
      );
      final returnedPath = reply.values.first.asObjectPath();
      if (returnedPath != requestPath) {
        unawaited(response.then((_) {}, onError: (_) {}));
        response = responseAt(returnedPath);
      }
      final closed = _closed = Completer<int>();
      final code = await Future.any([response.then((signal) => signal.values.first.asUint32()), closed.future]);
      _log.info('The portal answered $code');
      return switch (code) {
        0 => const ShareResult('', ShareResultStatus.success),
        1 => const ShareResult('', ShareResultStatus.dismissed),
        _ => ShareResult.unavailable,
      };
    } catch (e) {
      _log.warning('The OpenURI portal is not available, using xdg-open', e);
      await Process.start('xdg-open', [folder ? file.parent.path : file.path], mode: ProcessStartMode.detached);
      return ShareResult.unavailable;
    } finally {
      _pendingRequest = null;
      _closed = null;
      await handle.close();
      await client.close();
    }
  }
}
