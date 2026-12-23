import 'dart:io';

import 'package:immich_mobile/repositories/file_media.repository.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:photo_manager/photo_manager.dart' hide AssetType;

class LinuxFileMediaRepository extends FileMediaRepository {
  static final _log = Logger('LinuxFileMediaRepository');

  const LinuxFileMediaRepository();

  static Directory _targetDirectory() {
    var pictures = Platform.environment['HOME'] ?? Directory.current.path;
    try {
      final result = Process.runSync('xdg-user-dir', ['PICTURES']);
      final path = (result.stdout as String).trim();
      if (result.exitCode == 0 && path.isNotEmpty) {
        pictures = path;
      }
    } on ProcessException catch (_) {}
    return Directory(p.join(pictures, 'Immich'));
  }

  static String _freePath(Directory directory, String name) {
    final base = p.basenameWithoutExtension(name);
    final extension = p.extension(name);
    var candidate = p.join(directory.path, name);
    for (var i = 1; File(candidate).existsSync(); i++) {
      candidate = p.join(directory.path, '$base ($i)$extension');
    }
    return candidate;
  }

  Future<AssetEntity> _save(File source, String? title, int type) async {
    final directory = _targetDirectory();
    await directory.create(recursive: true);
    final name = title == null || title.isEmpty ? p.basename(source.path) : p.basename(title);
    final target = await source.copy(_freePath(directory, name));
    _log.info('Saved ${target.path}');
    final modified = target.statSync().modified.millisecondsSinceEpoch ~/ 1000;
    return AssetEntity(
      id: target.path,
      typeInt: type,
      width: 0,
      height: 0,
      title: p.basename(target.path),
      relativePath: directory.path,
      createDateSecond: modified,
      modifiedDateSecond: modified,
    );
  }

  @override
  Future<AssetEntity?> saveImageWithFile(String filePath, {String? title, String? relativePath}) =>
      _save(File(filePath), title, 1);

  @override
  Future<AssetEntity?> saveVideo(File file, {required String title, String? relativePath}) => _save(file, title, 2);

  @override
  Future<AssetEntity?> saveLivePhoto({required File image, required File video, required String title}) =>
      _save(image, title, 1);
}
