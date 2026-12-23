import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/infrastructure/linux/linux_local_image_api.dart';
import 'package:immich_mobile/infrastructure/linux/linux_network_api.dart';
import 'package:immich_mobile/infrastructure/linux/linux_platform_apis.dart';
import 'package:immich_mobile/infrastructure/linux/linux_remote_image_api.dart';
import 'package:immich_mobile/platform/background_worker_api.g.dart';
import 'package:immich_mobile/platform/background_worker_lock_api.g.dart';
import 'package:immich_mobile/platform/connectivity_api.g.dart';
import 'package:immich_mobile/platform/local_image_api.g.dart';
import 'package:immich_mobile/platform/native_sync_api.g.dart';
import 'package:immich_mobile/platform/network_api.g.dart';
import 'package:immich_mobile/platform/permission_api.g.dart';
import 'package:immich_mobile/platform/remote_image_api.g.dart';
import 'package:immich_mobile/platform/view_intent_api.g.dart';

BackgroundWorkerFgHostApi createBackgroundWorkerFgHostApi() =>
    CurrentPlatform.isLinux ? LinuxBackgroundWorkerFgHostApi() : BackgroundWorkerFgHostApi();

BackgroundWorkerLockApi createBackgroundWorkerLockApi() =>
    CurrentPlatform.isLinux ? LinuxBackgroundWorkerLockApi() : BackgroundWorkerLockApi();

NativeSyncApi createNativeSyncApi() => CurrentPlatform.isLinux ? LinuxNativeSyncApi() : NativeSyncApi();

PermissionApi createPermissionApi() => CurrentPlatform.isLinux ? LinuxPermissionApi() : PermissionApi();

ConnectivityApi createConnectivityApi() => CurrentPlatform.isLinux ? LinuxConnectivityApi() : ConnectivityApi();

ViewIntentHostApi createViewIntentHostApi() => CurrentPlatform.isLinux ? LinuxViewIntentHostApi() : ViewIntentHostApi();

final backgroundWorkerFgServiceProvider = Provider((_) => BackgroundWorkerFgService(createBackgroundWorkerFgHostApi()));

final backgroundWorkerLockServiceProvider = Provider<BackgroundWorkerLockService>(
  (_) => BackgroundWorkerLockService(createBackgroundWorkerLockApi()),
);

final nativeSyncApiProvider = Provider<NativeSyncApi>((_) => createNativeSyncApi());

final permissionApiProvider = Provider<PermissionApi>((_) => createPermissionApi());

final connectivityApiProvider = Provider<ConnectivityApi>((_) => createConnectivityApi());

final LocalImageApi localImageApi = CurrentPlatform.isLinux ? LinuxLocalImageApi() : LocalImageApi();

final RemoteImageApi remoteImageApi = CurrentPlatform.isLinux ? LinuxRemoteImageApi() : RemoteImageApi();

final NetworkApi networkApi = CurrentPlatform.isLinux ? LinuxNetworkApi.instance : NetworkApi();
