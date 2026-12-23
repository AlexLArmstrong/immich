import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/linux/linux_media_library.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

final linuxLibraryWatcherProvider = Provider<LinuxLibraryWatcher>((ref) {
  final watcher = LinuxLibraryWatcher(ref);
  ref.onDispose(watcher.stop);
  return watcher;
});

class LinuxLibraryWatcher {
  static final _log = Logger('LinuxLibraryWatcher');

  static const settleTime = Duration(seconds: 3);

  final Ref _ref;
  final _subscriptions = <StreamSubscription<FileSystemEvent>>[];
  Timer? _settle;
  bool _syncing = false;
  bool _changedWhileSyncing = false;
  bool _started = false;

  LinuxLibraryWatcher(this._ref);

  Future<void> start() async {
    if (!CurrentPlatform.isLinux || _started) {
      return;
    }
    _started = true;
    await _watchFolders();
  }

  void stop() {
    _started = false;
    _settle?.cancel();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  Future<void> _watchFolders() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    final roots = await LinuxMediaLibrary.instance.roots();
    final folders = await Isolate.run(() => _foldersUnder(roots));
    for (final folder in folders) {
      try {
        _subscriptions.add(
          Directory(folder)
              .watch(events: FileSystemEvent.create | FileSystemEvent.delete | FileSystemEvent.move)
              .listen(_onEvent, onError: (Object e) => _log.fine('Stopped watching $folder', e)),
        );
      } on FileSystemException catch (e) {
        _log.warning('Cannot watch $folder', e);
      }
    }
    _log.info('Watching ${folders.length} folder(s) for new photos and videos');
  }

  static List<String> _foldersUnder(List<String> roots) {
    final folders = <String>[];
    void visit(Directory directory) {
      folders.add(directory.path);
      try {
        for (final entry in directory.listSync(followLinks: false)) {
          if (entry is Directory && !p.basename(entry.path).startsWith('.')) {
            visit(entry);
          }
        }
      } on FileSystemException catch (_) {}
    }

    for (final root in roots) {
      final directory = Directory(root);
      if (directory.existsSync()) {
        visit(directory);
      }
    }
    return folders;
  }

  void _onEvent(FileSystemEvent event) {
    final name = p.basename(event.path);
    if (name.startsWith('.') || (!event.isDirectory && LinuxMediaLibrary.typeOf(event.path) == AssetType.other.index)) {
      return;
    }
    _settle?.cancel();
    _settle = Timer(settleTime, () => unawaited(_sync()));
  }

  Future<void> _untilUploadsFinish() async {
    if (_ref.read(backupProvider).uploadItems.isEmpty) {
      return;
    }
    _log.info('Waiting for the running backup before backing up the new files');
    final idle = Completer<void>();
    final subscription = _ref.listen(backupProvider, (_, state) {
      if (state.uploadItems.isEmpty && !idle.isCompleted) {
        idle.complete();
      }
    });
    try {
      await idle.future;
    } finally {
      subscription.close();
    }
  }

  Future<void> _sync() async {
    if (_syncing) {
      _changedWhileSyncing = true;
      return;
    }
    _syncing = true;
    try {
      _log.info('Library changed, syncing');
      final sync = _ref.read(backgroundSyncProvider);
      await sync.syncLocal(full: true);
      await sync.hashAssets();
      if (_started) {
        await _watchFolders();
      }
      final user = Store.tryGet(StoreKey.currentUser);
      if (SettingsRepository.instance.appConfig.backup.enabled && user != null) {
        await _untilUploadsFinish();
        await _ref.read(backupProvider.notifier).startForegroundBackup(user.id);
      }
    } catch (e, s) {
      _log.warning('Sync after a library change failed', e, s);
    } finally {
      _syncing = false;
      if (_changedWhileSyncing && _started) {
        _changedWhileSyncing = false;
        unawaited(_sync());
      }
    }
  }
}
