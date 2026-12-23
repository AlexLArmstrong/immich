import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/models/auth/biometric_status.model.dart';
import 'package:immich_mobile/repositories/biometric.repository.dart';
import 'package:local_auth/error_codes.dart' as auth_error;
import 'package:local_auth/local_auth.dart';
import 'package:logging/logging.dart';

class LinuxBiometricRepository extends BiometricRepository {
  static final _log = Logger('LinuxBiometricRepository');
  static const _service = 'net.reactivated.Fprint';
  static const _deviceInterface = 'net.reactivated.Fprint.Device';

  static const maxAttempts = 3;

  final DBusClient Function() _connect;
  final BuildContext? Function() _promptContext;

  LinuxBiometricRepository({DBusClient Function()? connect, BuildContext? Function()? promptContext})
    : _connect = connect ?? DBusClient.system,
      _promptContext = promptContext ?? (() => null),
      super(LocalAuthentication());

  @override
  Future<BiometricStatus> getStatus() async {
    final bus = _connect();
    try {
      final device = await _defaultDevice(bus);
      final fingers = await device.callMethod(_deviceInterface, 'ListEnrolledFingers', [
        const DBusString(''),
      ], replySignature: DBusSignature('as'));
      final enrolled = fingers.values.first.asStringArray().isNotEmpty;
      return BiometricStatus(
        canAuthenticate: enrolled,
        availableBiometrics: enrolled ? const [BiometricType.fingerprint] : const [],
      );
    } on DBusServiceUnknownException {
      _log.info('No fingerprint unlock: fprintd is not installed');
      return const BiometricStatus(canAuthenticate: false, availableBiometrics: []);
    } on DBusMethodResponseException catch (e) {
      _log.info('No fingerprint unlock: ${e.errorName}');
      return const BiometricStatus(canAuthenticate: false, availableBiometrics: []);
    } finally {
      await bus.close();
    }
  }

  @override
  Future<bool> authenticate(String? message) async {
    final bus = _connect();
    DBusRemoteObject? device;
    var claimed = false;
    var verifying = false;
    final prompt = _FingerprintPrompt(_promptContext(), message ?? StaticTranslations.instance.please_auth_to_access);
    final statuses = StreamController<(String, bool)>();
    final events = StreamIterator(statuses.stream);
    try {
      device = await _defaultDevice(bus);
      final signals = DBusRemoteObjectSignalStream(
        object: device,
        interface: _deviceInterface,
        name: 'VerifyStatus',
      ).listen((signal) => statuses.add((signal.values[0].asString(), signal.values[1].asBoolean())));
      try {
        await device.callMethod(_deviceInterface, 'Claim', [const DBusString('')], replySignature: DBusSignature(''));
        claimed = true;
        for (var attempt = 1; attempt <= maxAttempts; attempt++) {
          await device.callMethod(_deviceInterface, 'VerifyStart', [
            const DBusString('any'),
          ], replySignature: DBusSignature(''));
          verifying = true;
          prompt.show();
          final result = await _untilDone(events, prompt.cancelled);
          verifying = false;
          await device.callMethod(_deviceInterface, 'VerifyStop', [], replySignature: DBusSignature(''));
          switch (result) {
            case 'verify-match':
              return true;
            case 'verify-no-match':
              _log.info('Fingerprint did not match (attempt $attempt of $maxAttempts)');
              continue;
            case null:
              return false;
            default:
              _log.warning('Fingerprint verification failed: $result');
              throw PlatformException(code: auth_error.notAvailable, message: result);
          }
        }
        return false;
      } finally {
        await signals.cancel();
      }
    } on DBusServiceUnknownException {
      throw PlatformException(code: auth_error.notAvailable, message: 'fprintd is not installed');
    } on DBusMethodResponseException catch (e) {
      throw PlatformException(code: _errorCode(e.errorName), message: e.errorName);
    } finally {
      prompt.close();
      await events.cancel();
      unawaited(statuses.close());
      if (device != null) {
        if (verifying) {
          await _quietly(device.callMethod(_deviceInterface, 'VerifyStop', [], replySignature: DBusSignature('')));
        }
        if (claimed) {
          await _quietly(device.callMethod(_deviceInterface, 'Release', [], replySignature: DBusSignature('')));
        }
      }
      await bus.close();
    }
  }

  static Future<String?> _untilDone(StreamIterator<(String, bool)> events, Future<void> cancelled) async {
    var isCancelled = false;
    unawaited(cancelled.then((_) => isCancelled = true));
    while (true) {
      final next = await Future.any([events.moveNext(), cancelled.then((_) => false)]);
      if (isCancelled || !next) {
        return null;
      }
      final (result, done) = events.current;
      if (done) {
        return result;
      }
    }
  }

  static Future<DBusRemoteObject> _defaultDevice(DBusClient bus) async {
    final manager = DBusRemoteObject(bus, name: _service, path: DBusObjectPath('/net/reactivated/Fprint/Manager'));
    final reply = await manager.callMethod(
      'net.reactivated.Fprint.Manager',
      'GetDefaultDevice',
      [],
      replySignature: DBusSignature('o'),
    );
    return DBusRemoteObject(bus, name: _service, path: reply.values.first.asObjectPath());
  }

  static String _errorCode(String? errorName) => switch (errorName) {
    'net.reactivated.Fprint.Error.NoEnrolledPrints' => auth_error.notEnrolled,
    _ => auth_error.notAvailable,
  };

  static Future<void> _quietly(Future<void> call) async {
    try {
      await call;
    } on Exception catch (e) {
      _log.fine('Ignored while cleaning up: $e');
    }
  }
}

class _FingerprintPrompt {
  final BuildContext? _context;
  final String _message;
  final _cancelled = Completer<void>();
  bool _open = false;

  _FingerprintPrompt(this._context, this._message);

  Future<void> get cancelled => _cancelled.future;

  void show() {
    final context = _context;
    if (_open || context == null || !context.mounted) {
      return;
    }
    _open = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          icon: const Icon(Icons.fingerprint_rounded, size: 48),
          content: Text(_message, textAlign: TextAlign.center),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(StaticTranslations.instance.cancel)),
          ],
        ),
      ).then((_) {
        _open = false;
        if (!_cancelled.isCompleted) {
          _cancelled.complete();
        }
      }),
    );
  }

  void close() {
    final context = _context;
    if (_open && context != null && context.mounted) {
      _open = false;
      _cancelled.complete();
      Navigator.of(context, rootNavigator: true).pop();
    }
  }
}
