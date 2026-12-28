import 'dart:io';

import 'package:dietapp/bootstrap.dart';
import 'package:dietapp/config.dart';
import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/core/auth/auth_provider.dart';
import 'package:dietapp/core/auth/memory_auth_storage.dart';
import 'package:dietapp/core/config/server_url_policy.dart';
import 'package:dietapp/core/config/test_keys.dart';
import 'package:dietapp/data/repositories/auth_repository.dart';
import 'package:dietapp/features/login/login_screen.dart';
import 'package:dietapp/features/settings/settings_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_harness.dart';

/// Release builds are HTTPS only. Tests run in debug mode, so the release rule
/// is switched on through `debugHttpsOnlyOverride`.
void main() {
  tearDown(() => debugHttpsOnlyOverride = null);

  group('serverUrlError', () {
    test('debug builds accept plain HTTP', () {
      expect(httpsOnly, isFalse);
      expect(serverUrlError('http://10.0.2.2:8000'), isNull);
      expect(serverUrlError(''), isNull);
    });

    test('release builds accept only https origins', () {
      debugHttpsOnlyOverride = true;
      for (final ok in [
        'https://diet.example.com',
        ' HTTPS://diet.example.com:8443/ ',
      ]) {
        expect(serverUrlError(ok), isNull, reason: ok);
      }
      for (final bad in [
        'http://diet.example.com',
        'HTTP://diet.example.com',
        'http://10.0.2.2:8000',
        'diet.example.com',
        'https://',
        'ftp://diet.example.com',
        '',
      ]) {
        expect(serverUrlError(bad), httpsRequiredMessage, reason: bad);
      }
    });
  });

  test(
    'a release client refuses http before connecting to anything',
    skip: kIsWeb,
    () async {
      // A real listening server: it proves nothing arrives, not merely that
      // the call failed.
      // The test binding replaces HttpClient with a stub; use the real one.
      final stub = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = stub);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var connections = 0;
      server.listen((request) {
        connections++;
        request.response
          ..headers.contentType = ContentType.json
          ..write('{"ok": true, "version": "9"}')
          ..close();
      });
      final url = 'http://127.0.0.1:${server.port}';
      final repo = AuthRepository(ApiClient(buildDio(url)));

      // The same call works in a debug build.
      expect(await repo.healthCheck(url), '9');
      expect(connections, 1);

      debugHttpsOnlyOverride = true;
      await expectLater(
        repo.login(baseUrl: url, username: 'alice', password: 'secret'),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            httpsRequiredMessage,
          ),
        ),
      );
      await expectLater(repo.healthCheck(url), throwsA(isA<ApiException>()));
      expect(connections, 1);
    },
  );

  group('restoreSession', () {
    test('drops a session stored for an http server', () async {
      debugHttpsOnlyOverride = true;
      final storage = MemoryAuthStorage(
        baseUrl: 'http://old.example.com',
        token: 'jwt',
      );
      final (:session, :notice) = await restoreSession(storage);
      expect(session.isAuthenticated, isFalse);
      expect(session.baseUrl, 'http://old.example.com');
      expect(notice, httpsRequiredMessage);
      expect(await storage.getToken(), isNull);
    });

    test('keeps an https session, and an http one in debug', () async {
      final http = MemoryAuthStorage(baseUrl: 'http://dev:8000', token: 'jwt');
      expect((await restoreSession(http)).session.isAuthenticated, isTrue);

      debugHttpsOnlyOverride = true;
      final https = MemoryAuthStorage(
        baseUrl: 'https://diet.example.com',
        token: 'jwt',
      );
      final (:session, :notice) = await restoreSession(https);
      expect(session.isAuthenticated, isTrue);
      expect(notice, isNull);
    });
  });

  for (final (name, screen, open) in [
    ('login', const LoginScreen(), find.byKey(TestKeys.loginServer)),
    ('settings', const SettingsScreen(), find.text('Server URL')),
  ]) {
    testWidgets(
      'the $name server dialog rejects http and accepts https',
      skip: kIsWeb,
      (tester) async {
        debugHttpsOnlyOverride = true;
        final storage = MemoryAuthStorage(
          baseUrl: 'https://old.example.com',
          token: 'jwt-token',
        );
        await pumpScreen(
          tester,
          screen,
          authState: const AuthState(
            baseUrl: 'https://old.example.com',
            token: 'jwt-token',
            username: 'alice',
            role: 'user',
          ),
          authStorage: storage,
        );
        await tapFinder(tester, open);
        await tester.enterText(
          find.byKey(TestKeys.settingsServerUrl),
          'http://new.example.com',
        );
        await tapFinder(tester, find.byKey(TestKeys.settingsServerSave));
        expect(find.text(httpsRequiredMessage), findsOneWidget);
        expect(storage.getBaseUrl(), 'https://old.example.com');

        await tester.enterText(
          find.byKey(TestKeys.settingsServerUrl),
          'https://new.example.com',
        );
        await tapFinder(tester, find.byKey(TestKeys.settingsServerSave));
        expect(find.byKey(TestKeys.settingsServerUrl), findsNothing);
        final confirm = find.byKey(TestKeys.settingsServerConfirm);
        if (confirm.evaluate().isNotEmpty) await tapFinder(tester, confirm);
        expect(storage.getBaseUrl(), 'https://new.example.com');
        debugHttpsOnlyOverride = null;
      },
    );
  }

  test('the Android files agree with the Dart side', skip: kIsWeb, () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(
      gradle,
      contains('applicationId = "${AppConfig.androidApplicationId}"'),
    );
    String manifest(String variant) =>
        File('android/app/src/$variant/AndroidManifest.xml').readAsStringSync();
    expect(manifest('main'), contains('usesCleartextTraffic="false"'));
    expect(manifest('main'), contains('allowBackup="false"'));
    expect(manifest('main'), contains('@xml/data_extraction_rules'));
    expect(manifest('debug'), contains('usesCleartextTraffic="true"'));
    expect(manifest('profile'), contains('usesCleartextTraffic="true"'));
  });
}
