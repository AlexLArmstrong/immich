import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart' as data;
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/presentation/widgets/map/map.state.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:maplibre_gl/maplibre_gl.dart';

void _log(String message) => debugPrint('[map] $message');

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  required String what,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for $what');
    }
    await tester.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _hold(WidgetTester tester, String what, {int seconds = 5}) async {
  _log('holding on $what for ${seconds}s');
  await tester.pump(Duration(seconds: seconds));
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: map markers and camera', (tester) async {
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
    await _pumpUntil(tester, () => tester.any(find.byType(ThumbnailTile)), what: 'the timeline (log in first)');
    final container = ProviderScope.containerOf(tester.element(find.byType(ThumbnailTile).first));
    final router = container.read(appRouterProvider);

    unawaited(router.push(MapRoute(initialLocation: const LatLng(47.3769, 8.5417))));
    await _pumpUntil(tester, () => tester.any(find.byType(MapLibreMap)), what: 'the map');
    _log('map opened');

    await _pumpUntil(tester, () => tester.any(find.byType(fm.FlutterMap)), what: 'the Linux map view');
    final map = tester.widget<fm.FlutterMap>(find.byType(fm.FlutterMap)).mapController!;

    Future<int> markersInView() async {
      final bounds = map.camera.visibleBounds;
      final region = LatLngBounds(
        southwest: LatLng(bounds.south, bounds.west),
        northeast: LatLng(bounds.north, bounds.east),
      );
      final markers = await container.read(mapMarkerProvider(region).future);
      return (markers['features'] as List).length;
    }

    await tester.pump(const Duration(seconds: 4));
    _log('camera at ${map.camera.center} zoom ${map.camera.zoom.toStringAsFixed(1)}');
    _log('markers in view around Zurich: ${await markersInView()}');
    await _hold(tester, 'the map around Zurich');

    expect(map.move(const ll.LatLng(30, 0), 3), isTrue);
    await tester.pump(const Duration(seconds: 4));
    final zoomedOut = await markersInView();
    _log('markers in view zoomed out: $zoomedOut');
    await _hold(tester, 'the map zoomed out');
    expect(zoomedOut, greaterThan(0), reason: 'the test server has assets with a location');

    map.move(const ll.LatLng(35.6762, 139.6503), 11);
    await tester.pump(const Duration(seconds: 4));
    _log('markers in view around Tokyo: ${await markersInView()}');
    await _hold(tester, 'the map around Tokyo');

    await router.maybePop();
    await tester.pump(const Duration(seconds: 1));
    _log('done');
  });
}
