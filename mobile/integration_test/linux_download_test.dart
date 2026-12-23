import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart' as data;
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/providers/asset_viewer/download.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/repositories/download.repository.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

const _assetId = String.fromEnvironment('IMMICH_ASSET_ID');

void _log(String message) => debugPrint('[download] $message');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: download a photo to the device', (tester) async {
    final assetId = Platform.environment['IMMICH_ASSET_ID'] ?? _assetId;
    final pictures = (Process.runSync('xdg-user-dir', ['PICTURES']).stdout as String).trim();
    final target = Directory(p.join(pictures, 'Immich'));
    _log('saving into ${target.path}');

    await EasyLocalization.ensureInitialized();
    initLinuxApp();
    final (dataController, apiService) = await Bootstrap.initDomain();
    await app.initApp();
    await workerManagerPatch.init(dynamicSpawning: true, isolatesCount: max(Platform.numberOfProcessors - 1, 5));
    await tester.pumpWidget(
      ProviderScope(
        overrides: data.Store.overrideWith(dataController: dataController, apiService: apiService),
        child: const app.MainWidget(),
      ),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (!tester.any(find.byType(ThumbnailTile))) {
      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException('Timed out waiting for the timeline (log in first)');
      }
      await tester.pump(const Duration(milliseconds: 250));
    }
    final container = ProviderScope.containerOf(tester.element(find.byType(ThumbnailTile).first));

    final asset = await container.read(driftProvider).remoteAssetRepository.get(assetId);
    expect(asset, isNotNull, reason: 'IMMICH_ASSET_ID must name a synced remote asset');
    _log('downloading ${asset!.name}');

    container.read(downloadStateProvider);
    final enqueued = await container.read(downloadRepositoryProvider).downloadAllAssets([asset]);
    _log('enqueued: $enqueued');

    final saved = File(p.join(target.path, asset.name));
    final until = DateTime.now().add(const Duration(seconds: 60));
    while (!saved.existsSync()) {
      if (DateTime.now().isAfter(until)) {
        throw TimeoutException('Timed out waiting for ${saved.path}');
      }
      await tester.pump(const Duration(milliseconds: 250));
    }
    await tester.pump(const Duration(seconds: 1));
    _log('saved ${saved.path} (${saved.lengthSync()} bytes)');
    expect(saved.lengthSync(), greaterThan(1000), reason: 'an error page instead of the photo would be tiny');
    _log('done');
  });
}
