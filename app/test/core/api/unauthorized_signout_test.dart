import 'dart:convert';
import 'dart:typed_data';

import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A Dio adapter that answers one canned response without touching the
/// network. Used to drive the real `dioProvider` interceptor.
class _CannedAdapter implements HttpClientAdapter {
  _CannedAdapter(this.statusCode, this.body);

  final int statusCode;
  final Object? body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(body),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );

  @override
  void close({bool force = false}) {}
}

void main() {
  test(
    'a 401 response signs the session out and carries the server message',
    () async {
      final storage = MemoryAuthStorage(
        baseUrl: 'http://test.local',
        token: 'stored-token',
      );
      const session = AuthState(
        baseUrl: 'http://test.local',
        token: 'stored-token',
        username: 'alice',
        role: 'user',
      );
      final container = ProviderContainer(
        overrides: [
          authStorageProvider.overrideWithValue(storage),
          authStateProvider.overrideWith(() => AuthNotifier(session)),
        ],
      );
      addTearDown(container.dispose);

      // Take the real session-bound Dio (the one whose onUnauthorized signs
      // out) and only swap its transport for a canned 401.
      final dio = container.read(dioProvider);
      dio.httpClientAdapter = _CannedAdapter(401, {
        'error': {
          'code': 'unauthorized',
          'message': 'Account suspended',
          'details': <String, dynamic>{},
        },
      });

      await expectLater(
        container.read(apiClientProvider).getMap('/api/v1/meals'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'status', 401)
              .having((e) => e.isUnauthorized, 'isUnauthorized', isTrue),
        ),
      );
      await pumpEventQueue();

      expect(container.read(authStateProvider).isAuthenticated, isFalse);
      expect(container.read(sessionNoticeProvider), 'Account suspended');
      expect(await storage.getToken(), isNull);
    },
  );

  test(
    'a 401 without an envelope still signs out (no message shown)',
    () async {
      final storage = MemoryAuthStorage(
        baseUrl: 'http://test.local',
        token: 'stored-token',
      );
      const session = AuthState(
        baseUrl: 'http://test.local',
        token: 'stored-token',
        username: 'alice',
        role: 'user',
      );
      final container = ProviderContainer(
        overrides: [
          authStorageProvider.overrideWithValue(storage),
          authStateProvider.overrideWith(() => AuthNotifier(session)),
        ],
      );
      addTearDown(container.dispose);

      final dio = container.read(dioProvider);
      dio.httpClientAdapter = _CannedAdapter(401, 'plain text');

      await expectLater(
        container.read(apiClientProvider).getMap('/api/v1/meals'),
        throwsA(isA<ApiException>()),
      );
      await pumpEventQueue();

      expect(container.read(authStateProvider).isAuthenticated, isFalse);
      expect(container.read(sessionNoticeProvider), isNull);
      expect(await storage.getToken(), isNull);
    },
  );
}
