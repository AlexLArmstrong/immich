import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';

class LinuxWebAuth extends FlutterWebAuth2Platform {
  static const _channel = MethodChannel('app.alextran.immich/linux_web_auth');

  static void register() => FlutterWebAuth2Platform.instance = LinuxWebAuth();

  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) async {
    final result = await _channel.invokeMethod<String>('authenticate', {
      'url': url,
      'callbackUrlScheme': callbackUrlScheme,
    });
    return result!;
  }

  @override
  Future<void> clearAllDanglingCalls() async {}
}
