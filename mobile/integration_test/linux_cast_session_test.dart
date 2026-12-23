import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cast/device.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart' as data;
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/models/cast/cast_manager_state.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/providers/cast.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';

void _log(String message) => stderr.writeln('[cast] $message');

const _receiverName = 'Immich Test TV';

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition, {required String what}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 60));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for $what');
    }
    await tester.pump(const Duration(milliseconds: 250));
  }
}

List<Map<String, dynamic>> _receiverLog() => File(
  Platform.environment['IMMICH_CAST_LOG']!,
).readAsLinesSync().where((line) => line.isNotEmpty).map((line) => jsonDecode(line) as Map<String, dynamic>).toList();

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: cast a photo and a video to a receiver', (tester) async {
    final env = Platform.environment;
    final port = int.parse(env['IMMICH_CAST_PORT']!);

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
    final assets = container.read(driftProvider).remoteAssetRepository;
    final photo = await assets.get(env['IMMICH_ASSET_ID']!);
    final video = await assets.get(env['IMMICH_VIDEO_ID']!);
    expect(photo, isNotNull, reason: 'IMMICH_ASSET_ID must name a synced remote photo');
    expect(video, isNotNull, reason: 'IMMICH_VIDEO_ID must name a synced remote video');

    final cast = container.read(castProvider.notifier);
    CastManagerState state() => container.read(castProvider);

    await cast.connect(
      CastDestinationType.googleCast,
      CastDevice(
        serviceName: 'immich-test-tv',
        name: 'Chromecast - $_receiverName',
        host: '127.0.0.1',
        port: port,
        extras: const {'fn': _receiverName, 'md': 'Chromecast', 'ca': '4101'},
      ),
    );
    await _pumpUntil(tester, () => state().isCasting, what: 'the cast session');
    expect(state().receiverName, _receiverName);
    _log('casting to ${state().receiverName}');

    cast.loadMedia(photo!, false);
    await _pumpUntil(
      tester,
      () => _receiverLog().where((e) => e['event'] == 'fetch').isNotEmpty,
      what: 'the receiver to fetch the photo',
    );
    final photoFetch = _receiverLog().lastWhere((e) => e['event'] == 'fetch');
    _log(
      'receiver fetched the photo: HTTP ${photoFetch['status']}, ${photoFetch['bytes']} bytes, ${photoFetch['type']}',
    );
    expect(photoFetch['status'], 200, reason: 'the cast URL must carry a working session key');
    expect(photoFetch['type'], startsWith('image/'));

    cast.loadMedia(video!, false);
    await _pumpUntil(
      tester,
      () => _receiverLog().where((e) => e['event'] == 'fetch').length >= 2,
      what: 'the receiver to fetch the video',
    );
    final videoFetch = _receiverLog().lastWhere((e) => e['event'] == 'fetch');
    _log(
      'receiver fetched the video: HTTP ${videoFetch['status']}, ${videoFetch['bytes']} bytes, ${videoFetch['type']}',
    );
    expect(videoFetch['status'], 200);
    expect(videoFetch['type'], startsWith('video/'));
    await _pumpUntil(
      tester,
      () => state().castState == CastState.playing && state().duration == const Duration(milliseconds: 12500),
      what: 'the playing state and duration from the receiver',
    );
    _log('video playing, duration ${state().duration}');

    cast.pause();
    await _pumpUntil(tester, () => state().castState == CastState.paused, what: 'pause');
    cast.play();
    await _pumpUntil(tester, () => state().castState == CastState.playing, what: 'resume');
    _log('pause and resume reached the receiver');

    await cast.disconnect();
    await _pumpUntil(tester, () => !state().isCasting, what: 'the session to end');
    await tester.pump(const Duration(seconds: 2));
    final afterStop = _receiverLog()
        .where((e) => e['event'] == 'message')
        .map((e) => e['type'])
        .skipWhile((type) => type != 'STOP')
        .toList();
    expect(afterStop, isNot(contains('GET_STATUS')), reason: 'media status polling must end with the session');
    final types = _receiverLog().where((e) => e['event'] == 'message').map((e) => e['type']).toList();
    _log('receiver saw: ${types.toSet().join(', ')}');
    expect(types, containsAllInOrder(['CONNECT', 'LAUNCH', 'LOAD', 'LOAD', 'PAUSE', 'PLAY', 'STOP', 'CLOSE']));
    _log('done');
  });
}
