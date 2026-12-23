import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/presentation/widgets/asset_viewer/asset_viewer.page.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const _url = String.fromEnvironment('IMMICH_URL', defaultValue: 'http://localhost:2283');
const _email = String.fromEnvironment('IMMICH_EMAIL', defaultValue: 'admin@example.com');
const _password = String.fromEnvironment('IMMICH_PASSWORD', defaultValue: 'admin');

void _log(String message) => debugPrint('[smoke] $message');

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
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<int> _cachedImages() async {
  final dir = Directory(p.join((await getApplicationCacheDirectory()).path, 'remote_images'));
  if (!dir.existsSync()) {
    return 0;
  }
  return dir.listSync().whereType<File>().where((f) => !f.path.endsWith('.tmp')).length;
}

Future<void> _hold(WidgetTester tester, String what, {int seconds = 6}) async {
  _log('holding on $what for ${seconds}s');
  await tester.pump(Duration(seconds: seconds));
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: log in, load the timeline and open a photo', (tester) async {
    expect(Platform.isLinux, isTrue, reason: 'This smoke test targets the Linux desktop build');

    await EasyLocalization.ensureInitialized();
    initLinuxApp();
    final (dataController, apiService) = await Bootstrap.initDomain();
    await app.initApp();
    await workerManagerPatch.init(dynamicSpawning: true, isolatesCount: max(Platform.numberOfProcessors - 1, 5));

    await tester.pumpWidget(
      ProviderScope(
        overrides: Store.overrideWith(dataController: dataController, apiService: apiService),
        child: const app.MainWidget(),
      ),
    );
    final t = StaticTranslations.instance;
    _log('app started');

    final onLogin = find.text(t.login_form_endpoint_url);
    await _pumpUntil(
      tester,
      () => tester.any(onLogin) || tester.any(find.byType(ThumbnailTile)),
      what: 'the login page or the timeline',
    );

    if (tester.any(onLogin)) {
      _log('login page: entering $_url');
      await tester.enterText(find.byType(TextField).first, _url);
      await tester.tap(find.text(t.next));
      await _pumpUntil(tester, () => tester.any(find.text(t.password)), what: 'the email and password form');

      _log('server accepted, logging in as $_email');
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), _email);
      await tester.enterText(fields.at(1), _password);
      await tester.tap(find.text(t.login).last);
    } else {
      _log('already logged in');
    }

    final started = DateTime.now();
    await _pumpUntil(
      tester,
      () => tester.any(find.byType(ThumbnailTile)),
      what: 'timeline thumbnails',
      timeout: const Duration(seconds: 120),
    );
    _log(
      'timeline shows ${tester.widgetList(find.byType(ThumbnailTile)).length} tiles '
      'after ${DateTime.now().difference(started).inMilliseconds} ms',
    );

    final cachedBefore = await _cachedImages();
    await tester.pump(const Duration(seconds: 3));
    _log('cached images: $cachedBefore before, ${await _cachedImages()} after 3 s');
    await _hold(tester, 'the timeline');

    await tester.drag(find.byType(Scrollable).first, const Offset(0, -1500));
    await tester.pump(const Duration(seconds: 2));
    _log(
      'after scrolling: ${tester.widgetList(find.byType(ThumbnailTile)).length} tiles, '
      '${await _cachedImages()} cached images',
    );

    await tester.drag(find.byType(Scrollable).first, const Offset(0, 1500));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.byType(ThumbnailTile).first);
    await _pumpUntil(tester, () => tester.any(find.byType(AssetViewer)), what: 'the asset viewer');
    _log('asset viewer opened');

    await tester.pump(const Duration(seconds: 3));
    _log('cached images with the viewer open: ${await _cachedImages()}');
    await _hold(tester, 'the asset viewer');

    await tester.binding.handlePopRoute();
    await _pumpUntil(tester, () => !tester.any(find.byType(AssetViewer)), what: 'closing the asset viewer');
    _log('back on the timeline');

    for (var i = 0; i < 10; i++) {
      await tester.fling(find.byType(Scrollable).first, const Offset(0, -5000), 8000);
      await tester.pump(const Duration(milliseconds: 500));
    }
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.byType(ThumbnailTile).last);
    await _pumpUntil(tester, () => tester.any(find.byType(AssetViewer)), what: 'the asset viewer for the last asset');
    _log('opened the oldest asset (the test video)');
    await tester.pump(const Duration(seconds: 3));
    await _hold(tester, 'the video in the asset viewer');
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(seconds: 1));
    _log('done');
  });
}
