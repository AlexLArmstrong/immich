import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/platform/remote_image_api.g.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class LinuxRemoteImageApi extends RemoteImageApi {
  static const _cacheDirName = 'remote_images';
  static const _maxCacheBytes = 1024 * 1024 * 1024;
  static const _trimEvery = 200;

  final _log = Logger('LinuxRemoteImageApi');
  final _aborts = <int, Completer<void>>{};
  Future<Directory>? _cacheDir;
  int _writesSinceTrim = 0;
  Future<void>? _trimming;

  Future<Directory> get _dir => _cacheDir ??= () async {
    final dir = Directory(p.join((await getApplicationCacheDirectory()).path, _cacheDirName));
    await dir.create(recursive: true);
    return dir;
  }();

  @override
  Future<Map<String, int>?> requestImage(
    String url, {
    required int requestId,
    required bool preferEncoded,
    int? width,
    int? height,
  }) async {
    final abort = Completer<void>();
    _aborts[requestId] = abort;
    try {
      final bytes = await _load(url, abort);
      if (bytes == null || abort.isCompleted) {
        return null;
      }
      final pointer = malloc<Uint8>(bytes.length);
      pointer.asTypedList(bytes.length).setAll(0, bytes);
      return {'pointer': pointer.address, 'length': bytes.length};
    } on http.RequestAbortedException {
      return null;
    } catch (e, stack) {
      _log.warning('Failed to load $url', e, stack);
      return null;
    } finally {
      _aborts.remove(requestId);
    }
  }

  Future<Uint8List?> _load(String url, Completer<void> abort) async {
    final file = File(p.join((await _dir).path, sha256.convert(utf8.encode(url)).toString()));
    try {
      final bytes = await file.readAsBytes();
      unawaited(file.setLastModified(DateTime.now()).catchError((_) {}));
      return bytes;
    } on PathNotFoundException catch (_) {}

    final request = http.AbortableRequest('GET', Uri.parse(url), abortTrigger: abort.future);
    final response = await http.Response.fromStream(await NetworkRepository.client.send(request));
    if (response.statusCode != 200) {
      _log.warning('Server returned ${response.statusCode} for $url');
      return null;
    }

    final bytes = response.bodyBytes;
    unawaited(_store(file, bytes));
    return bytes;
  }

  Future<void> _store(File file, Uint8List bytes) async {
    try {
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } catch (e) {
      _log.fine('Could not cache ${file.path}', e);
      return;
    }
    if (++_writesSinceTrim >= _trimEvery) {
      _writesSinceTrim = 0;
      _trimming ??= _trim().whenComplete(() => _trimming = null);
    }
  }

  Future<void> _trim() async {
    final entries = <(File, FileStat)>[];
    await for (final entity in (await _dir).list()) {
      if (entity is File) {
        entries.add((entity, entity.statSync()));
      }
    }
    var total = entries.fold<int>(0, (sum, e) => sum + e.$2.size);
    if (total <= _maxCacheBytes) {
      return;
    }
    entries.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
    for (final (file, stat) in entries) {
      if (total <= _maxCacheBytes * 0.8) {
        break;
      }
      try {
        await file.delete();
        total -= stat.size;
      } catch (_) {}
    }
    _log.info('Trimmed image cache to ${total ~/ (1024 * 1024)} MiB');
  }

  @override
  Future<void> cancelRequest(int requestId) async {
    final abort = _aborts.remove(requestId);
    if (abort != null && !abort.isCompleted) {
      abort.complete();
    }
  }

  @override
  Future<void> releaseHeldImage() async {}

  @override
  Future<int> clearCache() async {
    final dir = await _dir;
    var freed = 0;
    await for (final entity in dir.list()) {
      if (entity is File) {
        try {
          freed += await entity.length();
          await entity.delete();
        } catch (_) {}
      }
    }
    return freed;
  }
}
