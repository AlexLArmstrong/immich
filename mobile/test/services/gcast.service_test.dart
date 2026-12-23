import 'dart:async';

import 'package:cast/session.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/models/sessions/session_create_response.model.dart';
import 'package:immich_mobile/repositories/gcast.repository.dart';
import 'package:immich_mobile/repositories/sessions_api.repository.dart';
import 'package:immich_mobile/services/gcast.service.dart';
import 'package:mocktail/mocktail.dart';

import '../repository.mocks.dart';

class _MockSessionsAPIRepository extends Mock implements SessionsAPIRepository {}

class _FakeGCastRepository extends Fake implements GCastRepository {
  final sentTypes = <String>[];

  @override
  void Function(CastSessionState)? onCastStatus;

  @override
  void Function(Map<String, dynamic>)? onCastMessage;

  @override
  void sendMessage(String namespace, Map<String, dynamic> message) => sentTypes.add(message['type'] as String);

  @override
  Future<void> disconnect() async {
    sentTypes.add('STOP');
    await Future.delayed(const Duration(milliseconds: 500));
    sentTypes.add('CLOSE');
  }
}

final _video = RemoteAsset(
  id: 'video-1',
  checksum: 'checksum',
  ownerId: 'owner',
  name: 'clip.mp4',
  type: AssetType.video,
  createdAt: DateTime(2024),
  updatedAt: DateTime(2024),
  uploadedAt: DateTime(2024),
  durationMs: 12500,
  isFavorite: false,
  isEdited: false,
);

void main() {
  late _FakeGCastRepository castRepository;
  late _MockSessionsAPIRepository sessionsRepository;
  late MockAssetApiRepository assetApiRepository;
  late GCastService sut;

  setUpAll(() async {
    final db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db));
    await Store.put(StoreKey.serverEndpoint, 'http://immich.test/api');
  });

  setUp(() {
    castRepository = _FakeGCastRepository();
    sessionsRepository = _MockSessionsAPIRepository();
    assetApiRepository = MockAssetApiRepository();
    when(() => sessionsRepository.createSession(any(), any(), duration: any(named: 'duration'))).thenAnswer(
      (_) async => SessionCreateResponse(
        createdAt: '2024-01-01T00:00:00Z',
        current: false,
        deviceOS: 'Google Cast',
        deviceType: 'Cast',
        expiresAt: DateTime.now().add(const Duration(minutes: 15)).toIso8601String(),
        id: 'session',
        token: 'token',
        updatedAt: '2024-01-01T00:00:00Z',
      ),
    );
    when(() => assetApiRepository.getAssetMIMEType(any())).thenAnswer((_) async => 'video/mp4');
    sut = GCastService(castRepository, sessionsRepository, assetApiRepository);
  });

  test('stops polling the media status when disconnecting', () {
    fakeAsync((async) {
      castRepository.onCastStatus!(CastSessionState.connected);
      unawaited(sut.loadMedia(_video, false));
      async.elapse(const Duration(seconds: 1));
      expect(castRepository.sentTypes, containsAllInOrder(['LOAD', 'GET_STATUS']));

      unawaited(sut.disconnect());
      async.elapse(const Duration(seconds: 2));

      final afterStop = castRepository.sentTypes.skipWhile((type) => type != 'STOP').toList();
      expect(afterStop, ['STOP', 'CLOSE']);
    });
  });
}
