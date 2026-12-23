import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/data/store.dart' as data;
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/pages/share_intent/share_intent.page.dart';
import 'package:immich_mobile/providers/asset_viewer/share_intent_upload.provider.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:integration_test/integration_test.dart';

void _log(String message) => debugPrint('[open] $message');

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

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: open files with Immich', (tester) async {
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

    await _pumpUntil(tester, () => tester.any(find.byType(ShareIntentPage)), what: 'the share upload page');
    final container = ProviderScope.containerOf(tester.element(find.byType(ShareIntentPage)));
    final names = container.read(shareIntentUploadProvider).map((a) => a.fileName).toSet();
    _log('share upload page shows $names');
    _log('holding on the share upload page for 4s');
    await tester.pump(const Duration(seconds: 4));

    await tester.tap(find.text(StaticTranslations.instance.upload));
    await _pumpUntil(
      tester,
      () async => (await _serverFileNames()).containsAll(names),
      what: 'the opened files on the server',
    );
    _log('all opened files are on the server');
    _log('holding on the share upload page after the upload for 3s');
    await tester.pump(const Duration(seconds: 3));
    _log('done');
  });
}
