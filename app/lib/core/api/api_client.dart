import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_provider.dart';
import '../config/server_url_policy.dart';
import 'api_exception.dart';

/// Builds the Dio used for API calls. The single place a Dio is constructed.
///
/// Responses are bare snake_case objects (no `{success, data}` envelope), so
/// no unwrapping happens here — only auth injection and error translation.
Dio buildDio(
  String baseUrl, {
  String? token,
  void Function(String? message)? onUnauthorized,
}) {
  final dio = Dio(
    BaseOptions(
      baseUrl: baseUrl.replaceAll(RegExp(r'/+$'), ''),
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      headers: {'Accept': 'application/json'},
    ),
  );

  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        // The one place every request passes, so a stored or built-in http://
        // origin is refused before anything (a password included) is sent.
        final blocked = serverUrlError(options.uri.toString());
        if (blocked != null) {
          return handler.reject(
            DioException(requestOptions: options, message: blocked),
          );
        }
        if (token != null && token.isNotEmpty) {
          options.headers['Authorization'] = 'Bearer $token';
        }
        handler.next(options);
      },
      onError: (error, handler) {
        // The token is missing, expired, or the account was suspended after
        // the token was issued (the server verifies status per request):
        // drop the session so the router redirect lands back on /login, and
        // carry the envelope's message so the login screen can explain the
        // sign-out instead of the user seeing a silent bounce.
        if (error.response?.statusCode == 401) {
          onUnauthorized?.call(
            parseErrorEnvelope(error.response?.data)?.message,
          );
        }
        handler.next(error);
      },
    ),
  );

  return dio;
}

/// Human-readable message for a failed request.
String describeError(DioException e) =>
    ApiException.fromDioException(e).message;

/// Thin typed wrapper over Dio. Every failure leaves here as an [ApiException].
class ApiClient {
  ApiClient(this._dio);

  final Dio _dio;

  Future<Map<String, dynamic>> getMap(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) => _guard(() async {
    final response = await _dio.get<dynamic>(
      path,
      queryParameters: queryParameters,
    );
    return _asMap(response.data);
  });

  Future<Map<String, dynamic>> postMap(String path, {Object? body}) =>
      _guard(() async {
        final response = await _dio.post<dynamic>(path, data: body);
        return _asMap(response.data);
      });

  Future<Map<String, dynamic>> putMap(String path, {Object? body}) =>
      _guard(() async {
        final response = await _dio.put<dynamic>(path, data: body);
        return _asMap(response.data);
      });

  /// `PATCH` — the v2 merge-patch verb (meals header + items replace).
  Future<Map<String, dynamic>> patchMap(String path, {Object? body}) =>
      _guard(() async {
        final response = await _dio.patch<dynamic>(path, data: body);
        return _asMap(response.data);
      });

  /// For endpoints that answer `204` with an empty body.
  Future<void> deleteForEmpty(String path) =>
      _guard(() => _dio.delete<dynamic>(path));

  /// For `POST` actions that answer `204` (e.g. resetting onboarding).
  Future<void> postForEmpty(String path, {Object? body}) =>
      _guard(() => _dio.post<dynamic>(path, data: body));

  Future<T> _guard<T>(Future<T> Function() request) async {
    try {
      return await request();
    } on DioException catch (e) {
      throw ApiException.fromDioException(e);
    }
  }

  Map<String, dynamic> _asMap(dynamic data) {
    if (data is Map) return Map<String, dynamic>.from(data);
    throw ApiException(
      'Expected a JSON object but received ${data.runtimeType}',
    );
  }
}

/// Rebuilt whenever the base URL or the token changes, because both are baked
/// into the client at construction time.
final dioProvider = Provider<Dio>((ref) {
  final auth = ref.watch(authStateProvider);
  return buildDio(
    auth.baseUrl,
    token: auth.token,
    onUnauthorized: (message) {
      if (message != null && message.isNotEmpty) {
        ref.read(sessionNoticeProvider.notifier).show(message);
      }
      ref.read(authStateProvider.notifier).signOut();
    },
  );
});

final apiClientProvider = Provider<ApiClient>(
  (ref) => ApiClient(ref.watch(dioProvider)),
);
