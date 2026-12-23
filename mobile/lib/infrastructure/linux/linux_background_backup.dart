import 'dart:async';

import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:logging/logging.dart';

final linuxBackgroundBackupProvider = Provider<LinuxBackgroundBackup>((ref) {
  final backgroundBackup = LinuxBackgroundBackup(ref);
  ref.onDispose(backgroundBackup._dispose);
  return backgroundBackup;
});

class LinuxBackgroundBackup with WidgetsBindingObserver {
  static final _log = Logger('LinuxBackgroundBackup');
  static const _channel = MethodChannel('app.alextran.immich/linux_window');
  static const _notificationId = 0x1B4C;
  static const stallTimeout = Duration(minutes: 2);

  static const settleTime = Duration(seconds: 5);

  final Ref _ref;
  ProviderSubscription<BackupState>? _backup;
  Timer? _stalled;
  Timer? _done;

  LinuxBackgroundBackup(this._ref);

  bool get isWaiting => _backup != null;

  bool launchedHidden = false;

  Future<void> init() async {
    if (!CurrentPlatform.isLinux) {
      return;
    }
    _channel.setMethodCallHandler(_handle);
    WidgetsBinding.instance.addObserver(this);
    launchedHidden = await _channel.invokeMethod<bool>('launchedHidden') ?? false;
    if (launchedHidden) {
      _log.info('Started in the background; backing up new photos until the app is opened');
    }
  }

  Future<Object?> _handle(MethodCall call) async {
    if (call.method != 'shown') {
      throw MissingPluginException();
    }
    _log.info('Window shown again, staying open');
    _stopWaiting();
    await _cancelNotification();
    return null;
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    if (isWaiting || !_keepRunningForBackup()) {
      return AppExitResponse.exit;
    }
    await _channel.invokeMethod<void>('hide');
    return AppExitResponse.cancel;
  }

  bool _keepRunningForBackup() {
    final backup = _ref.read(backupProvider);
    if (!SettingsRepository.instance.appConfig.backup.enabled || backup.uploadItems.isEmpty) {
      return false;
    }
    _log.info('Window closed during a backup, ${backup.remainderCount} left; finishing it in the background');
    _backup = _ref.listen(backupProvider, (_, state) => _onProgress(state));
    _onProgress(backup);
    final t = StaticTranslations.instance;
    unawaited(_notify(t.uploading_media, t.backup_background_service_in_progress_notification));
    return true;
  }

  void _onProgress(BackupState state) {
    _stalled?.cancel();
    _stalled = Timer(stallTimeout, () {
      _log.warning('Backup made no progress for ${stallTimeout.inMinutes} min, quitting');
      unawaited(_quit(finished: false));
    });
    _done?.cancel();
    if (state.uploadItems.isEmpty) {
      _done = Timer(settleTime, () => unawaited(_quit(finished: state.remainderCount <= 0)));
    }
  }

  Future<void> _quit({required bool finished}) async {
    _stopWaiting();
    _log.info(finished ? 'Backup finished, quitting' : 'Quitting with the backup unfinished');
    if (finished) {
      final t = StaticTranslations.instance;
      await _notify(t.upload_finished, t.backup_background_service_complete_notification);
    } else {
      await _cancelNotification();
    }
    await _channel.invokeMethod<void>('quit');
  }

  void _dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopWaiting();
  }

  void _stopWaiting() {
    _backup?.close();
    _backup = null;
    _stalled?.cancel();
    _done?.cancel();
  }

  FlutterLocalNotificationsPlugin get _notifications => FlutterLocalNotificationsPlugin();

  Future<void> _cancelNotification() async {
    try {
      await _notifications.cancel(id: _notificationId);
    } catch (e) {
      _log.warning('Could not remove the notification', e);
    }
  }

  Future<void> _notify(String title, String body) async {
    try {
      await _notifications.show(
        id: _notificationId,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(linux: LinuxNotificationDetails()),
      );
    } catch (e) {
      _log.warning('Could not show a notification', e);
    }
  }
}
