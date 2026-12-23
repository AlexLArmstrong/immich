import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart' as data;
import 'package:immich_mobile/domain/models/album/local_album.model.dart';
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/infrastructure/linux/linux_media_library.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/pages/backup/backup.page.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/providers/backup/backup.provider.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

const _album = 'Holidays';

void _log(String message) => File(
  Platform.environment['IMMICH_TEST_LOG'] ?? '/dev/stderr',
).writeAsStringSync('[close] $message\n', mode: FileMode.append, flush: true);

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
  static final _close = _process.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
    'gtk_window_close',
  );
  static final _getpid = _process.lookupFunction<Int32 Function(), int Function()>('getpid');
  static final _gettid = _process.lookupFunction<Int32 Function(), int Function()>('gettid');

  static bool get onMainThread => _getpid() == _gettid();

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

  static void closeVisibleWindows() => _visibleWindows().forEach(_close);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: closing the window during a backup finishes it, then quits', (tester) async {
    final bigFile = File(Platform.environment['IMMICH_BIG_FILE']!);
    final roots = await LinuxMediaLibrary.instance.roots();
    final albumDir = roots.map((r) => Directory(p.join(r, _album))).firstWhere((d) => d.existsSync());
    expect(_Gtk.onMainThread, isTrue, reason: 'GTK may only be called from its main thread');
    Logger.root.onRecord.listen((r) => _log('${r.loggerName}: ${r.message} ${r.error ?? ''}'));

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
    if (Platform.environment['IMMICH_CLOSE_IDLE'] == '1') {
      _log('nothing uploading; closing the window');
      _Gtk.closeVisibleWindows();
      await tester.pump(const Duration(seconds: 30));
      fail('the app did not quit when its window closed');
    }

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
    await tester.pump(const Duration(seconds: 8));

    final name = 'big_${DateTime.now().millisecondsSinceEpoch}.mp4';
    final copy = await bigFile.copy(p.join(albumDir.path, name));
    await copy.writeAsString(name, mode: FileMode.append);
    _log('saved $name (${copy.lengthSync() ~/ (1 << 20)} MiB) into $_album');

    await _pumpUntil(
      tester,
      () => container.read(backupProvider).uploadItems.isNotEmpty,
      what: 'an upload in flight',
      timeout: const Duration(seconds: 60),
    );
    _log('uploading; closing the window');
    expect(_Gtk.visibleWindowCount, greaterThan(0));
    _Gtk.closeVisibleWindows();
    await tester.pump(const Duration(seconds: 1));
    final visible = _Gtk.visibleWindowCount;
    _log('visible windows after closing: $visible');
    expect(visible, 0);
    _log('waiting for the app to quit once $name is uploaded');
    await tester.pump(const Duration(minutes: 3));
    fail('the app did not quit after the backup');
  });
}
