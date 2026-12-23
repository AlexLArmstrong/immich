import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class LinuxMediaLibrary {
  LinuxMediaLibrary._();

  static final LinuxMediaLibrary instance = LinuxMediaLibrary._();

  static final _log = Logger('LinuxMediaLibrary');
  static const foldersFile = 'media_folders.json';

  static const imageExtensions = {
    '.3fr',
    '.ari',
    '.arw',
    '.avif',
    '.bmp',
    '.cap',
    '.cin',
    '.cr2',
    '.cr3',
    '.crw',
    '.dcr',
    '.dng',
    '.erf',
    '.fff',
    '.gif',
    '.heic',
    '.heif',
    '.hif',
    '.iiq',
    '.insp',
    '.jp2',
    '.jpe',
    '.jpeg',
    '.jpg',
    '.jxl',
    '.k25',
    '.kdc',
    '.mrw',
    '.nef',
    '.nrw',
    '.orf',
    '.ori',
    '.pef',
    '.png',
    '.psd',
    '.raf',
    '.raw',
    '.rw2',
    '.rwl',
    '.sr2',
    '.srf',
    '.srw',
    '.svg',
    '.tif',
    '.tiff',
    '.webp',
    '.x3f',
  };
  static const videoExtensions = {
    '.3gp',
    '.3gpp',
    '.avi',
    '.flv',
    '.insv',
    '.m2t',
    '.m2ts',
    '.m4v',
    '.mkv',
    '.mov',
    '.mp4',
    '.mpe',
    '.mpeg',
    '.mpg',
    '.mts',
    '.vob',
    '.webm',
    '.wmv',
  };

  Map<String, List<LinuxMediaFile>> _albums = const {};
  final Map<String, LinuxMediaFile> _byId = {};
  bool _cancelled = false;

  static int typeOf(String path) {
    final extension = p.extension(path).toLowerCase();
    if (imageExtensions.contains(extension)) {
      return AssetType.image.index;
    }
    if (videoExtensions.contains(extension)) {
      return AssetType.video.index;
    }
    return AssetType.other.index;
  }

  Future<List<String>> roots() async {
    final fromEnv = Platform.environment['IMMICH_LINUX_FOLDERS'];
    if (fromEnv != null && fromEnv.trim().isNotEmpty) {
      return fromEnv.split(':').where((s) => s.trim().isNotEmpty).map(p.normalize).toList();
    }
    try {
      final file = File(p.join((await getApplicationSupportDirectory()).path, foldersFile));
      if (file.existsSync()) {
        return (jsonDecode(await file.readAsString()) as List).cast<String>().map(p.normalize).toList();
      }
    } catch (e) {
      _log.warning('Ignoring unreadable $foldersFile', e);
    }
    final defaults = <String>[];
    for (final name in ['PICTURES', 'VIDEOS']) {
      try {
        final result = Process.runSync('xdg-user-dir', [name]);
        final path = (result.stdout as String).trim();
        if (result.exitCode == 0 && path.isNotEmpty && path != Platform.environment['HOME']) {
          defaults.add(p.normalize(path));
        }
      } on ProcessException catch (_) {}
    }
    return defaults;
  }

  Future<void> scan() async {
    _cancelled = false;
    final roots = await this.roots();
    final stopwatch = Stopwatch()..start();
    final albums = await Isolate.run(() => _scanRoots(roots));
    _albums = albums;
    _byId
      ..clear()
      ..addEntries(albums.values.expand((files) => files).map((f) => MapEntry(f.path, f)));
    _log.info(
      'Scanned ${roots.length} folder(s) in ${stopwatch.elapsedMilliseconds} ms: '
      '${albums.length} album(s), ${_byId.length} asset(s)',
    );
  }

  static Map<String, List<LinuxMediaFile>> _scanRoots(List<String> roots) {
    final albums = <String, List<LinuxMediaFile>>{};
    for (final root in roots) {
      final dir = Directory(root);
      if (!dir.existsSync()) {
        continue;
      }
      void visit(Directory directory) {
        final List<FileSystemEntity> entries;
        try {
          entries = directory.listSync(followLinks: false);
        } on FileSystemException {
          return;
        }
        for (final entry in entries) {
          final name = p.basename(entry.path);
          if (name.startsWith('.')) {
            continue;
          }
          if (entry is Directory) {
            visit(entry);
          } else if (entry is File) {
            final type = typeOf(entry.path);
            if (type == 0) {
              continue;
            }
            try {
              final stat = entry.statSync();
              (albums[directory.path] ??= []).add(
                LinuxMediaFile(path: entry.path, type: type, modified: stat.modified, size: stat.size),
              );
            } on FileSystemException catch (_) {}
          }
        }
      }

      visit(dir);
    }
    return albums;
  }

  LinuxMediaFile? file(String id) => _byId[id] ?? _statFile(id);

  LinuxMediaFile? _statFile(String path) {
    final type = typeOf(path);
    final file = File(path);
    if (type == 0 || !file.existsSync()) {
      return null;
    }
    final stat = file.statSync();
    return LinuxMediaFile(path: path, type: type, modified: stat.modified, size: stat.size);
  }

  List<PlatformAlbum> albums() => [
    for (final MapEntry(key: path, value: files) in _albums.entries)
      PlatformAlbum(
        id: path,
        name: p.basename(path),
        updatedAt: files.map((f) => f.modifiedSeconds).fold<int>(0, (a, b) => a > b ? a : b),
        isCloud: false,
        assetCount: files.length,
      ),
  ]..sort((a, b) => a.id.compareTo(b.id));

  List<LinuxMediaFile> filesIn(String albumId) => _albums[albumId] ?? const [];

  void cancel() => _cancelled = true;

  Future<List<HashResult>> hash(List<String> ids) async {
    _cancelled = false;
    final results = <HashResult>[];
    for (var i = 0; i < ids.length && !_cancelled; i += 16) {
      final batch = ids.sublist(i, i + 16 > ids.length ? ids.length : i + 16);
      final hashes = await Isolate.run(() => batch.map(_hashFile).toList());
      results.addAll(hashes);
    }
    return results;
  }

  static HashResult _hashFile(String path) {
    try {
      final output = _DigestSink();
      final input = sha1.startChunkedConversion(output);
      final raf = File(path).openSync();
      try {
        final buffer = List<int>.filled(1 << 20, 0);
        while (true) {
          final read = raf.readIntoSync(buffer);
          if (read == 0) {
            break;
          }
          input.add(read == buffer.length ? buffer : buffer.sublist(0, read));
        }
      } finally {
        raf.closeSync();
      }
      input.close();
      return HashResult(assetId: path, hash: base64.encode(output.events.single.bytes));
    } catch (e) {
      return HashResult(assetId: path, error: e.toString());
    }
  }
}

class LinuxMediaFile {
  final String path;

  final int type;
  final DateTime modified;
  final int size;

  const LinuxMediaFile({required this.path, required this.type, required this.modified, required this.size});

  int get modifiedSeconds => modified.millisecondsSinceEpoch ~/ 1000;

  PlatformAsset toPlatformAsset() => PlatformAsset(
    id: path,
    name: p.basename(path),
    type: type,
    createdAt: modifiedSeconds,
    updatedAt: modifiedSeconds,
    durationMs: 0,
    orientation: 0,
    isFavorite: false,
    size: size,
    playbackStyle: type == AssetType.video.index ? PlatformAssetPlaybackStyle.video : PlatformAssetPlaybackStyle.image,
  );
}

class _DigestSink implements Sink<Digest> {
  final events = <Digest>[];

  @override
  void add(Digest event) => events.add(event);

  @override
  void close() {}
}
