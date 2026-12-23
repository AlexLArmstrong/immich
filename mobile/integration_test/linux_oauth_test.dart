import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/linux/linux_app.dart';
import 'package:immich_mobile/infrastructure/linux/linux_web_auth.dart';
import 'package:immich_mobile/main.dart' as app;
import 'package:immich_mobile/services/oauth.service.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:integration_test/integration_test.dart';

void _log(String message) => stderr.writeln('[oauth] $message');

final class _GList extends Struct {
  external Pointer<Void> data;
  external Pointer<_GList> next;
  external Pointer<_GList> prev;
}

int _closeSignInWindows() {
  final process = DynamicLibrary.process();
  final listToplevels = process.lookupFunction<Pointer<_GList> Function(), Pointer<_GList> Function()>(
    'gtk_window_list_toplevels',
  );
  final freeList = process.lookupFunction<Void Function(Pointer<_GList>), void Function(Pointer<_GList>)>(
    'g_list_free',
  );
  final transientFor = process
      .lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
        'gtk_window_get_transient_for',
      );
  final close = process.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('gtk_window_close');
  final list = listToplevels();
  var closed = 0;
  for (var node = list; node != nullptr; node = node.ref.next) {
    if (transientFor(node.ref.data) != nullptr) {
      close(node.ref.data);
      closed++;
    }
  }
  freeList(list);
  return closed;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Linux: OAuth login through the sign-in window', (tester) async {
    final server = Platform.environment['IMMICH_SERVER'] ?? 'http://localhost:2283';
    await EasyLocalization.ensureInitialized();
    initLinuxApp();
    final (_, apiService) = await Bootstrap.initDomain();
    await app.initApp();

    final random = Random.secure();
    final state = base64Url.encode(List.generate(24, (_) => random.nextInt(256)));
    final codeVerifier = base64Url.encode(List.generate(42, (_) => random.nextInt(256)));
    final codeChallenge = base64Url.encode(sha256.convert(utf8.encode(codeVerifier)).bytes).replaceAll('=', '');

    final oauth = OAuthService(apiService);
    final login = await tester.runAsync(() async {
      final authorizeUrl = await oauth.getOAuthServerUrl(server, state, codeChallenge);
      _log('provider page: ${Uri.parse(authorizeUrl!).replace(query: '')}');
      return oauth.oAuthLogin(authorizeUrl, state, codeVerifier).timeout(const Duration(seconds: 60));
    });
    _log('signed in as ${login?.userEmail} (${login?.name})');
    expect(login?.accessToken, isNotEmpty);
    expect(login?.userEmail, 'oauth.user@example.com');
  });

  testWidgets('Linux: closing the sign-in window cancels the login', (tester) async {
    final server = Platform.environment['IMMICH_SERVER'] ?? 'http://localhost:2283';
    final pending = LinuxWebAuth().authenticate(url: server, callbackUrlScheme: 'app.immich', options: const {});
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    expect(_closeSignInWindows(), 1);
    final error = await tester.runAsync(() async {
      try {
        await pending;
        return null;
      } on PlatformException catch (e) {
        return e;
      }
    });
    _log('closing the sign-in window ended the login with ${error?.code}');
    expect(error?.code, 'CANCELED');
  });
}
