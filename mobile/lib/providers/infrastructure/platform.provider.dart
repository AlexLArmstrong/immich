import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:immich_mobile/platform/background_worker_lock_api.g.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/local_image_api.g.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/platform/network_api.g.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/platform/remote_image_api.g.dart';
import 'package:immich_mobile/platform/view_intent_api.g.dart';

BackgroundWorkerFgHostApi createBackgroundWorkerFgHostApi() => BackgroundWorkerFgHostApi();

BackgroundWorkerLockApi createBackgroundWorkerLockApi() => BackgroundWorkerLockApi();

NativeSyncApi createNativeSyncApi() => NativeSyncApi();

PermissionApi createPermissionApi() => PermissionApi();

ConnectivityApi createConnectivityApi() => ConnectivityApi();

ViewIntentHostApi createViewIntentHostApi() => ViewIntentHostApi();

final backgroundWorkerFgServiceProvider = Provider((_) => BackgroundWorkerFgService(createBackgroundWorkerFgHostApi()));

final backgroundWorkerLockServiceProvider = Provider<BackgroundWorkerLockService>(
  (_) => BackgroundWorkerLockService(createBackgroundWorkerLockApi()),
);

final nativeSyncApiProvider = Provider<NativeSyncApi>((_) => createNativeSyncApi());

final permissionApiProvider = Provider<PermissionApi>((_) => createPermissionApi());

final connectivityApiProvider = Provider<ConnectivityApi>((_) => createConnectivityApi());

final LocalImageApi localImageApi = LocalImageApi();

final RemoteImageApi remoteImageApi = RemoteImageApi();

final NetworkApi networkApi = NetworkApi();
