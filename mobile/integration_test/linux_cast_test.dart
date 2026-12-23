import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/repositories/gcast.repository.dart';
import 'package:integration_test/integration_test.dart';

void _log(String message) => stderr.writeln('[cast] $message');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Linux: Google Cast discovery runs through Avahi', (tester) async {
    final devices = await tester.runAsync(() => GCastRepository().listDestinations());
    expect(devices, isNotNull);
    _log('discovery finished: ${devices!.length} receiver(s)${devices.map((d) => ' ${d.name}').join()}');
  });
}
