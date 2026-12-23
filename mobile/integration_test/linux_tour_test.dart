import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:auto_route/auto_route.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart' as data;
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/pages/common/settings.page.dart';
import 'package:immich_mobile/presentation/widgets/images/thumbnail_tile.widget.dart';
import 'package:immich_mobile/providers/backup/backup_album.provider.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';

void _log(String message) => debugPrint('[tour] $message');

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

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: tour of the screens', (tester) async {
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
    _log('timeline loaded');

    final container = ProviderScope.containerOf(tester.element(find.byType(ThumbnailTile).first));
    final router = container.read(appRouterProvider);

    final errors = <String, List<String>>{};
    var current = 'start';
    final previousOnError = FlutterError.onError;
    FlutterError.onError = (details) {
      (errors[current] ??= []).add(details.exceptionAsString().split('\n').first);
      previousOnError?.call(details);
    };

    Future<void> visit(String name, PageRouteInfo route, {int seconds = 4}) async {
      current = name;
      _log('opening $name');
      unawaited(router.push(route));
      await tester.pump(const Duration(seconds: 2));
      _log('holding on $name for ${seconds}s');
      await tester.pump(Duration(seconds: seconds));
      await router.maybePop();
      await tester.pump(const Duration(seconds: 1));
    }

    final localAlbums = container.read(backupAlbumProvider);
    if (localAlbums.isNotEmpty) {
      await visit('local album ${localAlbums.first.name}', LocalTimelineRoute(album: localAlbums.first));
    }
    await visit('local albums', const LocalAlbumsRoute());
    await visit('search', const SearchRoute());
    await visit('albums', const AlbumsRoute());
    await visit('favorites', const FavoriteRoute());
    await visit('archive', const ArchiveRoute());
    await visit('trash', const TrashRoute());
    await visit('people', const PeopleCollectionRoute());
    await visit('places', PlaceRoute());
    await visit('map', MapRoute());
    await visit('recently added', const RecentlyAddedRoute());
    await visit('shared links', const SharedLinkRoute());
    await visit('partners', const PartnerRoute());
    await visit('locked folder', const LockedFolderRoute());
    await visit('memories', const MemoryListRoute());
    await visit('settings', const SettingsRoute());
    for (final section in SettingSection.values) {
      await visit('settings: ${section.name}', SettingsSubRoute(section: section), seconds: 2);
    }
    await visit('app log', const AppLogRoute());
    await visit('sync status', const SyncStatusRoute());

    FlutterError.onError = previousOnError;
    if (errors.isEmpty) {
      _log('no errors on any screen');
    }
    for (final MapEntry(key: screen, value: messages) in errors.entries) {
      _log('errors on $screen: ${messages.toSet().join(' | ')}');
    }
    _log('done');
  });
}
