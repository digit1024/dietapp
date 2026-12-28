import 'dart:convert';
import 'dart:io';

import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dietapp/data/repositories/account_email_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// The wire format, against a local HTTP server.
void main() {
  late HttpServer server;
  late String url;
  final requests = <({String path, Map<String, dynamic> body, String? auth})>[];
  var status = 200;
  var answer = <String, dynamic>{};

  setUp(() async {
    HttpOverrides.global = null;
    requests.clear();
    status = 200;
    answer = {};
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      final text = await utf8.decoder.bind(request).join();
      requests.add((
        path: request.uri.path,
        body: text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>,
        auth: request.headers.value('authorization'),
      ));
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(answer));
      await request.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  AccountEmailRepository repository() =>
      AccountEmailRepository(ApiClient(buildDio(url, token: 'secret')));

  test('public calls carry no token and say the app can show a code', () async {
    await repository().register(
      baseUrl: url,
      username: 'alice',
      password: 'password123',
      email: ' a@b.co ',
    );
    final sent = requests.single;
    expect(sent.path, '/api/v1/register');
    expect(sent.auth, isNull);
    expect(sent.body['email'], 'a@b.co');
    expect(sent.body['email_code'], true);
    expect(sent.body['language'], isNotEmpty);
  });

  test('confirming returns the account status', () async {
    answer = {'status': 'active', 'session': {}};
    expect(
      await repository().confirmSignup(
        baseUrl: url,
        username: 'alice',
        password: 'password123',
        code: '123456',
      ),
      'active',
    );
    expect(requests.single.path, '/api/v1/registration/confirm');
  });

  test('a refused code arrives as its stable code', () async {
    status = 400;
    answer = {
      'error': {'code': 'invalid_code', 'message': 'no', 'details': {}},
    };
    await expectLater(
      repository().confirmPasswordReset(
        baseUrl: url,
        email: 'a@b.co',
        code: '123456',
        newPassword: 'password123',
      ),
      throwsA(
        isA<ApiException>().having((e) => e.code, 'code', 'invalid_code'),
      ),
    );
    expect(requests.single.path, '/api/v1/password-reset/confirm');
  });

  test('changing the address uses the session', () async {
    await repository().requestEmailChange(
      email: 'a@b.co',
      currentPassword: 'pw',
    );
    await repository().confirmEmailChange('123456');
    expect(requests.map((r) => r.path), [
      '/api/v1/me/email',
      '/api/v1/me/email/confirm',
    ]);
    expect(requests.map((r) => r.auth).toSet(), {'Bearer secret'});
  });
}
