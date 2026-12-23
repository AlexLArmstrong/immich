import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart' as data;
import 'package:immich_mobile/domain/models/settings_key.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/infrastructure/linux/linux_autostart.dart';
import 'package:immich_mobile/infrastructure/linux/linux_background_backup.dart';
import 'package:immich_mobile/infrastructure/linux/linux_media_library.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

const _album = 'Holidays';

void _log(String message) => File(
  Platform.environment['IMMICH_TEST_LOG'] ?? '/dev/stderr',
).writeAsStringSync('[hidden] $message\n', mode: FileMode.append, flush: true);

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

final class _GList extends Struct {
  external Pointer<Void> data;
  external Pointer<_GList> next;
  external Pointer<_GList> prev;
}

final class _Gtk {
  static final _process = DynamicLibrary.process();
  static final _listToplevels = _process.lookupFunction<Pointer<_GList> Function(), Pointer<_GList> Function()>(
    'gtk_window_list_toplevels',
  );
  static final _freeList = _process.lookupFunction<Void Function(Pointer<_GList>), void Function(Pointer<_GList>)>(
    'g_list_free',
  );
  static final _isVisible = _process.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
    'gtk_widget_get_visible',
  );

  static List<Pointer<Void>> _visibleWindows() {
    final list = _listToplevels();
    final windows = <Pointer<Void>>[];
    for (var node = list; node != nullptr; node = node.ref.next) {
      if (_isVisible(node.ref.data) != 0) {
        windows.add(node.ref.data);
      }
    }
    _freeList(list);
    return windows;
  }

  static int get visibleWindowCount => _visibleWindows().length;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: a background start backs up without a window until the app is opened', (tester) async {
    final roots = await LinuxMediaLibrary.instance.roots();
    final albumDir = roots.map((r) => Directory(p.join(r, _album))).firstWhere((d) => d.existsSync());
    Logger.root.onRecord.listen((r) {
      if (r.loggerName.startsWith('Linux')) {
        _log('${r.loggerName}: ${r.message} ${r.error ?? ''}');
      }
    });

    await EasyLocalization.ensureInitialized();
    initLinuxApp();
    final (dataController, apiService) = await Bootstrap.initDomain();
    await app.initApp();
    await workerManagerPatch.init(dynamicSpawning: true, isolatesCount: max(Platform.numberOfProcessors - 1, 5));
    await SettingsRepository.instance.write(SettingsKey.backupEnabled, true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: data.Store.overrideWith(dataController: dataController, apiService: apiService),
        child: const app.MainWidget(),
      ),
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(app.MainWidget)));
    await _pumpUntil(
      tester,
      () => container.read(linuxBackgroundBackupProvider).launchedHidden,
      what: 'the background start (run with --background)',
    );
    await tester.pump(const Duration(seconds: 10));
    _log('visible windows after a background start: ${_Gtk.visibleWindowCount}');
    expect(_Gtk.visibleWindowCount, 0);

    final autostart = LinuxAutostart.entry;
    expect(autostart.existsSync(), isTrue, reason: 'backup is on, so the app starts at login');
    final exec = autostart.readAsLinesSync().firstWhere((line) => line.startsWith('Exec='));
    _log('autostart entry ${autostart.path}: $exec');
    expect(exec, endsWith(' --background'));

    final name = 'hidden_${DateTime.now().millisecondsSinceEpoch}.jpg';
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
    await _pumpUntil(
      tester,
      () async => (await _serverFileNames()).contains(name),
      what: '$name on the server',
      timeout: const Duration(seconds: 90),
    );
    _log('$name reached the server without a window; visible windows: ${_Gtk.visibleWindowCount}');
    expect(_Gtk.visibleWindowCount, 0);

    final opened = await Process.run(Platform.resolvedExecutable, const []);
    _log('opened Immich again (exit ${opened.exitCode})');
    await _pumpUntil(tester, () => _Gtk.visibleWindowCount > 0, what: 'the window after opening the app');
    expect(container.read(linuxBackgroundBackupProvider).isWaiting, isFalse);
    _log('the window is shown');

    await SettingsRepository.instance.write(SettingsKey.backupEnabled, false);
    await _pumpUntil(tester, () => !autostart.existsSync(), what: 'the autostart entry to go with backup off');
    _log('backup off removed the autostart entry; done');
  });
}
