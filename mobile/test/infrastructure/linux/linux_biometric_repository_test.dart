import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/infrastructure/linux/linux_biometric_repository.dart';
import 'package:local_auth/error_codes.dart' as auth_error;
import 'package:local_auth/local_auth.dart';

const _deviceInterface = 'net.reactivated.Fprint.Device';
final _devicePath = DBusObjectPath('/net/reactivated/Fprint/Device/0');

class _FakeManager extends DBusObject {
  bool hasDevice = true;

  _FakeManager() : super(DBusObjectPath('/net/reactivated/Fprint/Manager'));

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    if (methodCall.name != 'GetDefaultDevice') {
      return DBusMethodErrorResponse.unknownMethod();
    }
    return hasDevice
        ? DBusMethodSuccessResponse([_devicePath])
        : DBusMethodErrorResponse('net.reactivated.Fprint.Error.NoSuchDevice');
  }
}

class _FakeDevice extends DBusObject {
  List<String> fingers = ['right-index-finger'];
  final scans = <List<(String, bool)>>[];
  final calls = <String>[];

  _FakeDevice() : super(_devicePath);

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) async {
    calls.add(methodCall.name);
    switch (methodCall.name) {
      case 'ListEnrolledFingers':
        return fingers.isEmpty
            ? DBusMethodErrorResponse('net.reactivated.Fprint.Error.NoEnrolledPrints')
            : DBusMethodSuccessResponse([DBusArray.string(fingers)]);
      case 'VerifyStart':
        if (fingers.isEmpty) {
          return DBusMethodErrorResponse('net.reactivated.Fprint.Error.NoEnrolledPrints');
        }
        if (scans.isNotEmpty) {
          final statuses = scans.removeAt(0);
          Timer(const Duration(milliseconds: 20), () async {
            for (final (result, done) in statuses) {
              await emitSignal(_deviceInterface, 'VerifyStatus', [DBusString(result), DBusBoolean(done)]);
            }
          });
        }
        return DBusMethodSuccessResponse();
      case 'Claim' || 'VerifyStop' || 'Release':
        return DBusMethodSuccessResponse();
    }
    return DBusMethodErrorResponse.unknownMethod();
  }
}

void main() {
  late DBusServer server;
  late DBusAddress address;
  late DBusClient service;
  late _FakeManager manager;
  late _FakeDevice device;
  late LinuxBiometricRepository repository;

  setUp(() async {
    server = DBusServer();
    address = await server.listenAddress(DBusAddress.unix(dir: Directory.systemTemp));
    service = DBusClient(address);
    manager = _FakeManager();
    device = _FakeDevice();
    await service.requestName('net.reactivated.Fprint');
    await service.registerObject(manager);
    await service.registerObject(device);
    repository = LinuxBiometricRepository(connect: () => DBusClient(address));
  });

  tearDown(() async {
    await service.close();
    await server.close();
  });

  group('getStatus', () {
    test('offers the fingerprint when a finger is enrolled', () async {
      final status = await repository.getStatus();
      expect(status.canAuthenticate, isTrue);
      expect(status.availableBiometrics, [BiometricType.fingerprint]);
    });

    test('offers nothing when no finger is enrolled', () async {
      device.fingers = [];
      final status = await repository.getStatus();
      expect(status.canAuthenticate, isFalse);
      expect(status.availableBiometrics, isEmpty);
    });

    test('offers nothing without a reader', () async {
      manager.hasDevice = false;
      expect((await repository.getStatus()).canAuthenticate, isFalse);
    });

    test('offers nothing without fprintd', () async {
      await service.releaseName('net.reactivated.Fprint');
      expect((await repository.getStatus()).canAuthenticate, isFalse);
    });
  });

  group('authenticate', () {
    test('succeeds on a match after a retried scan, then releases the reader', () async {
      device.scans.add([('verify-retry-scan', false), ('verify-match', true)]);
      expect(await repository.authenticate('unlock'), isTrue);
      expect(device.calls, ['Claim', 'VerifyStart', 'VerifyStop', 'Release']);
    });

    test('lets the user try again after a scan that does not match', () async {
      device.scans
        ..add([('verify-no-match', true)])
        ..add([('verify-match', true)]);
      expect(await repository.authenticate('unlock'), isTrue);
      expect(device.calls.where((call) => call == 'VerifyStart'), hasLength(2));
    });

    test('fails after ${LinuxBiometricRepository.maxAttempts} scans that do not match', () async {
      for (var i = 0; i < LinuxBiometricRepository.maxAttempts; i++) {
        device.scans.add([('verify-no-match', true)]);
      }
      expect(await repository.authenticate('unlock'), isFalse);
      expect(device.calls.last, 'Release');
    });

    test('reports no enrolled finger the way local_auth does', () async {
      device.fingers = [];
      await expectLater(
        repository.authenticate('unlock'),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', auth_error.notEnrolled)),
      );
      expect(device.calls.last, 'Release');
    });

    testWidgets('shows a prompt while waiting for a finger, and cancelling it gives up', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: const SizedBox()));
      final prompting = LinuxBiometricRepository(
        connect: () => DBusClient(address),
        promptContext: () => navigator.currentContext,
      );
      late Future<bool> result;
      await tester.runAsync(() async {
        result = prompting.authenticate('Unlock the locked folder');
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.fingerprint_rounded), findsOneWidget);
      expect(find.text('Unlock the locked folder'), findsOneWidget);

      await tester.tap(find.byType(TextButton));
      await tester.pumpAndSettle();
      expect(await tester.runAsync(() => result), isFalse);
      expect(find.byIcon(Icons.fingerprint_rounded), findsNothing);
      expect(device.calls, ['Claim', 'VerifyStart', 'VerifyStop', 'Release']);
    });

    test('reports a disconnected reader as not available', () async {
      device.scans.add([('verify-disconnected', true)]);
      await expectLater(
        repository.authenticate('unlock'),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', auth_error.notAvailable)),
      );
    });
  });
}
