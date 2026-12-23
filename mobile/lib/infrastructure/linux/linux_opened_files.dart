import 'dart:async';

import 'package:flutter/services.dart';

class LinuxOpenedFiles {
  static const _channel = MethodChannel('app.alextran.immich/linux_open');

  final _opened = StreamController<List<String>>.broadcast();
  bool _listening = false;

  Future<List<String>> take() async => (await _channel.invokeListMethod<String>('takeOpenedFiles')) ?? const [];

  Stream<List<String>> get opened {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'filesOpened') {
          final files = await take();
          if (files.isNotEmpty) {
            _opened.add(files);
          }
        }
      });
    }
    return _opened.stream;
  }
}
