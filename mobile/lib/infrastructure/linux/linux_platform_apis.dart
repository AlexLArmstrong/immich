import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:immich_mobile/platform/background_worker_lock_api.g.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/platform/view_intent_api.g.dart';
import 'package:logging/logging.dart';

class LinuxBackgroundWorkerLockApi extends BackgroundWorkerLockApi {
  @override
  Future<void> lock() async {}

  @override
  Future<void> unlock() async {}
}

class LinuxBackgroundWorkerFgHostApi extends BackgroundWorkerFgHostApi {
  static final _log = Logger('LinuxBackgroundWorkerFgHostApi');

  @override
  Future<void> enable() async => _log.fine('Background backup is not available on Linux');

  @override
  Future<void> saveNotificationMessage(String title, String body) async {}

  @override
  Future<void> configure(BackgroundWorkerSettings settings) async {}

  @override
  Future<void> disable() async {}

  @override
  Future<bool> wasLaunchedInBackground() async => false;
}

class LinuxNativeSyncApi extends NativeSyncApi {
  @override
  Future<bool> shouldFullSync() async => true;

  @override
  Future<SyncDelta> getMediaChanges() async =>
      SyncDelta(hasChanges: false, updates: const [], deletes: const [], assetAlbums: const {});

  @override
  Future<void> checkpointSync() async {}

  @override
  Future<void> clearSyncCheckpoint() async {}

  @override
  Future<List<String>> getAssetIdsForAlbum(String albumId) async => const [];

  @override
  Future<List<PlatformAlbum>> getAlbums() async => const [];

  @override
  Future<int> getAssetsCountSince(String albumId, int timestamp) async => 0;

  @override
  Future<List<PlatformAsset>> getAssetsForAlbum(String albumId, {int? updatedTimeCond}) async => const [];

  @override
  Future<List<HashResult>> hashAssets(List<String> assetIds, {bool allowNetworkAccess = false}) async => const [];

  @override
  Future<void> cancelHashing() async {}

  @override
  Future<void> cancelSync() async {}

  @override
  Future<Map<String, List<PlatformAsset>>> getTrashedAssets() async => const {};

  @override
  Future<bool> restoreFromTrashById(String mediaId, int type) async => false;

  @override
  Future<List<CloudIdResult>> getCloudIdForAssetIds(List<String> assetIds) async => [
    for (final id in assetIds) CloudIdResult(assetId: id, errorKind: CloudIdErrorKind.notFound),
  ];
}

class LinuxPermissionApi extends PermissionApi {
  @override
  Future<PermissionStatus> isIgnoringBatteryOptimizations() async => PermissionStatus.granted;

  @override
  Future<bool> hasManageMediaPermission() async => false;

  @override
  Future<bool> requestManageMediaPermission() async => false;

  @override
  Future<bool> manageMediaPermission() async => false;
}

class LinuxConnectivityApi extends ConnectivityApi {
  @override
  Future<List<NetworkCapability>> getCapabilities() async => const [
    NetworkCapability.wifi,
    NetworkCapability.unmetered,
  ];
}

class LinuxViewIntentHostApi extends ViewIntentHostApi {
  @override
  Future<ViewIntentPayload?> consumeViewIntent() async => null;
}
