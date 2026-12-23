import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/linux/linux_storage_repository.dart';
import 'package:immich_mobile/infrastructure/repositories/storage.repository.dart';

final storageRepositoryProvider = Provider<StorageRepository>(
  (ref) => CurrentPlatform.isLinux ? LinuxStorageRepository() : StorageRepository(),
);
