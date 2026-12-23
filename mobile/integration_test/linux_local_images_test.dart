import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/linux/linux_local_image_api.dart';
import 'package:immich_mobile/infrastructure/linux/linux_media_library.dart';
import 'package:integration_test/integration_test.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

void _log(String message) => File(
  '${Platform.environment['IMMICH_TEST_FORMATS']}.log',
).writeAsStringSync('[images] $message\n', mode: FileMode.append, flush: true);

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('Linux: local thumbnails in every library format', (tester) async {
    await tester.runAsync(() => _checkFormats());
  });
}

Future<void> _checkFormats() async {
  Logger.root.level = Level.FINE;
  Logger.root.onRecord.listen((r) => _log('log ${r.loggerName}: ${r.message} ${r.error ?? ''}'));
  MediaKit.ensureInitialized();
  final folder = Directory(Platform.environment['IMMICH_TEST_FORMATS']!);
  final api = LinuxLocalImageApi();
  var requestId = 0;
  final failures = <String>[];
  for (final file in folder.listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path))) {
    final name = p.basename(file.path);
    final isVideo = LinuxMediaLibrary.typeOf(file.path) == 2;
    _log('$name: loading');
    final decoded = await api.requestImage(
      file.path,
      requestId: requestId++,
      width: 256,
      height: 256,
      isVideo: isVideo,
      preferEncoded: false,
    );
    if (decoded == null) {
      failures.add(name);
      _log('$name: no thumbnail');
      continue;
    }
    malloc.free(Pointer<Uint8>.fromAddress(decoded['pointer']!));
    _log('$name: ${decoded['width']}x${decoded['height']} RGBA');
  }
  _log(failures.isEmpty ? 'every format has a thumbnail' : 'no thumbnail for $failures');
  expect(failures, isEmpty);
}
