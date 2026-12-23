import 'dart:io';

import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/linux/linux_media_library.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';
import 'package:photo_manager/photo_manager.dart';

class LinuxStorageRepository extends StorageRepository {
  final LinuxMediaLibrary _library;

  LinuxStorageRepository([LinuxMediaLibrary? library]) : _library = library ?? LinuxMediaLibrary.instance;

  File? _existing(String assetId) {
    final file = File(assetId);
    if (!file.existsSync()) {
      log.warning("File for asset $assetId does not exist");
      return null;
    }
    return file;
  }

  @override
  Future<File?> getFileForAsset(String assetId) async => _existing(assetId);

  @override
  Future<File?> getMotionFileForAsset(LocalAsset asset) async => null;

  @override
  Future<AssetEntity?> getAssetEntityForAsset(LocalAsset asset) async {
    final file = _library.file(asset.id);
    if (file == null) {
      log.warning("Cannot find file for asset ${asset.id}, name: ${asset.name}");
      return null;
    }
    return AssetEntity(
      id: asset.id,
      typeInt: file.type,
      width: asset.width ?? 0,
      height: asset.height ?? 0,
      title: asset.name,
      relativePath: file.path,
      createDateSecond: file.modifiedSeconds,
      modifiedDateSecond: file.modifiedSeconds,
    );
  }

  @override
  Future<bool> isAssetAvailableLocally(String assetId) async => File(assetId).existsSync();

  @override
  Future<File?> loadFileFromCloud(String assetId, {PMProgressHandler? progressHandler}) async => _existing(assetId);

  @override
  Future<File?> loadMotionFileFromCloud(String assetId, {PMProgressHandler? progressHandler}) async => null;

  @override
  Future<void> clearCache() async {}
}
