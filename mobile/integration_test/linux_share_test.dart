import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/infrastructure/linux/linux_share.dart';
import 'package:integration_test/integration_test.dart';
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

void _log(String message) => stderr.writeln('[share] $message');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Linux: sharing a photo opens the chooser, and closing it dismisses the share', (tester) async {
    initLinuxApp();
    final photo = File('${Directory.systemTemp.createTempSync('immich_share_').path}/shared_photo.jpg');
    final made = await Process.run('ffmpeg', [
      '-loglevel',
      'error',
      '-y',
      '-f',
      'lavfi',
      '-i',
      'testsrc2=size=320x240:rate=1',
      '-frames:v',
      '1',
      photo.path,
    ]);
    expect(made.exitCode, 0, reason: '${made.stderr}');
    expect(SharePlatform.instance, isA<LinuxSharePlatform>());

    final result = await tester.runAsync(() async {
      final sharing = SharePlatform.instance.shareXFiles([XFile(photo.path)]);
      await Future<void>.delayed(const Duration(seconds: 3));
      final closed = await LinuxSharePlatform.cancelPendingShare();
      _log('chooser open after 3 s: $closed');
      expect(closed, isTrue);
      return sharing.timeout(const Duration(seconds: 10));
    });
    _log('share result: ${result?.status}');
    expect(result?.status, ShareResultStatus.dismissed);
    await photo.parent.delete(recursive: true);
  });
}
