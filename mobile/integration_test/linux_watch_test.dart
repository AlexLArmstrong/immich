import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart' as data;
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/infrastructure/linux/linux_media_library.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/pages/backup/backup.page.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

const _album = 'Holidays';

void _log(String message) => debugPrint('[watch] $message');

Future<void> _pumpUntil(
  WidgetTester tester,
  FutureOr<bool> Function() condition, {
  required String what,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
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

Future<Set<String>> _serverFileNames() async {
  final endpoint = Store.get(StoreKey.serverEndpoint);
  final response = await NetworkRepository.client.post(
    Uri.parse('$endpoint/search/metadata'),
    headers: {'content-type': 'application/json'},
    body: jsonEncode({'size': 1000}),
  );
  final items = (jsonDecode(response.body) as Map)['assets']['items'] as List;
  return {for (final item in items) (item as Map)['originalFileName'] as String};
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: new files in a backup folder are uploaded while the app runs', (tester) async {
    final roots = await LinuxMediaLibrary.instance.roots();
    final albumDir = roots.map((r) => Directory(p.join(r, _album))).firstWhere((d) => d.existsSync());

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

    await tester.tap(find.byIcon(Icons.backup_rounded).first);
    await _pumpUntil(tester, () => tester.any(find.byType(BackupPage)), what: 'the backup page');
    await tester.pump(const Duration(seconds: 2));
    final container = ProviderScope.containerOf(tester.element(find.byType(BackupPage)));
    final selected = container
        .read(backupAlbumProvider)
        .any((a) => a.name == _album && a.backupSelection == BackupSelection.selected);
    expect(selected, isTrue, reason: 'run linux_backup_test first, it selects $_album');
    final toggle = find.byType(Switch);
    if (!tester.widget<Switch>(toggle.first).value) {
      await tester.tap(toggle.first);
      await tester.pump(const Duration(seconds: 2));
    }
    _log('backup is on for $_album');
    await tester.pump(const Duration(seconds: 8));

    final name = 'new_${DateTime.now().millisecondsSinceEpoch}.jpg';
    final created = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=640x480:rate=1',
      '-vf',
      "drawtext=text='$name':fontsize=32:x=20:y=20:fontcolor=white",
      '-frames:v',
      '1',
      p.join(albumDir.path, name),
    ]);
    expect(created.exitCode, 0, reason: '${created.stderr}');
    _log('saved $name into $_album');

    final started = DateTime.now();
    await _pumpUntil(
      tester,
      () async => (await _serverFileNames()).contains(name),
      what: '$name on the server',
      timeout: const Duration(seconds: 90),
    );
    _log('$name reached the server after ${DateTime.now().difference(started).inSeconds} s');
    await _hold(tester, 'the backup page after the automatic upload');

    await tester.tap(find.byType(Switch).first);
    await tester.pump(const Duration(seconds: 1));
    _log('backup turned off again; done');
  });
}
