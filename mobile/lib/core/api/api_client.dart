import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_provider.dart';
import 'api_exception.dart';

class ApiClient {
  ApiClient(this._dio);

  final Dio _dio;

  Dio get dio => _dio;

  Future<T> getData<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
    T Function(dynamic json)? parser,
  }) async {
    final response = await _dio.get<Map<String, dynamic>>(
      path,
      queryParameters: queryParameters,
    );
    return _parseResponse(response, parser);
  }

  Future<T> postData<T>(
    String path, {
    Object? data,
    T Function(dynamic json)? parser,
  }) async {
    final response = await _dio.post<Map<String, dynamic>>(path, data: data);
    return _parseResponse(response, parser);
  }

  Future<T> putData<T>(
    String path, {
    Object? data,
    T Function(dynamic json)? parser,
  }) async {
    final response = await _dio.put<Map<String, dynamic>>(path, data: data);
    return _parseResponse(response, parser);
  }

  Future<void> delete(String path) async {
    final response = await _dio.delete(path);
    if (response.statusCode == 204) return;
    if (response.data is Map<String, dynamic>) {
      final body = response.data as Map<String, dynamic>;
      if (body['success'] == false) {
        throw ApiException(
          body['error']?.toString() ?? 'Request failed',
          code: body['code']?.toString(),
          statusCode: response.statusCode,
        );
      }
    }
  }

  T _parseResponse<T>(
    Response<Map<String, dynamic>> response,
    T Function(dynamic json)? parser,
  ) {
    final body = response.data;
    if (body == null) {
      throw ApiException('Empty response', statusCode: response.statusCode);
    }
    if (body['success'] != true) {
      throw ApiException(
        body['error']?.toString() ?? 'Request failed',
        code: body['code']?.toString(),
        statusCode: response.statusCode,
      );
    }
    final data = body['data'];
    if (parser != null) return parser(data);
    return data as T;
  }
}

final dioProvider = Provider<Dio>((ref) {
  final auth = ref.watch(authStateProvider);
  final dio = Dio(
    BaseOptions(
      baseUrl: auth.baseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 30),
      headers: {'Content-Type': 'application/json'},
    ),
  );

  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final key = ref.read(authStateProvider).apiKey;
        if (key != null && key.isNotEmpty) {
          options.headers['Authorization'] = 'ApiKey $key';
        }
        handler.next(options);
      },
      onError: (error, handler) {
        final response = error.response;
        if (response?.data is Map<String, dynamic>) {
          final data = response!.data as Map<String, dynamic>;
          handler.reject(
            DioException(
              requestOptions: error.requestOptions,
              response: response,
              error: ApiException(
                data['error']?.toString() ?? error.message ?? 'Network error',
                code: data['code']?.toString(),
                statusCode: response.statusCode,
              ),
            ),
          );
          return;
        }
        handler.next(error);
      },
    ),
  );

  return dio;
});

final apiClientProvider = Provider<ApiClient>((ref) {
  return ApiClient(ref.watch(dioProvider));
});
