import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class AuthRepository {
  Future<Map<String, dynamic>> pair({
    required String baseUrl,
    required String code,
    required String deviceLabel,
  }) async {
    final dio = Dio(
      BaseOptions(
        baseUrl: baseUrl.replaceAll(RegExp(r'/+$'), ''),
        connectTimeout: const Duration(seconds: 15),
      ),
    );
    final response = await dio.post<Map<String, dynamic>>(
      '/api/v1/auth/pair',
      data: {'code': code, 'deviceLabel': deviceLabel},
    );
    final body = response.data;
    if (body == null || body['success'] != true) {
      throw Exception(body?['error'] ?? 'Pairing failed');
    }
    return body['data'] as Map<String, dynamic>;
  }

  Future<bool> healthCheck(String baseUrl) async {
    final dio = Dio(
      BaseOptions(
        baseUrl: baseUrl.replaceAll(RegExp(r'/+$'), ''),
        connectTimeout: const Duration(seconds: 10),
      ),
    );
    final response = await dio.get<Map<String, dynamic>>('/health');
    return response.data?['success'] == true;
  }
}

final authRepositoryProvider = Provider<AuthRepository>((ref) {
  return AuthRepository();
});
