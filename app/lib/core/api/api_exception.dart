import 'package:dio/dio.dart';

/// Every failure that reaches the UI is an [ApiException].
///
/// The server answers non-2xx requests with one envelope
/// (`{"error": {"code", "message", "details"}}`, see docs/STACK.md §4); this
/// class is its Dart mirror.
class ApiException implements Exception {
  ApiException(
    this.message, {
    this.code,
    this.statusCode,
    this.details = const {},
  });

  /// Builds an exception from a failed request, unwrapping the error envelope
  /// when there is one and falling back to a per-[DioExceptionType] message.
  factory ApiException.fromDioException(DioException e) {
    final envelope = parseErrorEnvelope(e.response?.data);
    if (envelope != null) {
      return ApiException(
        envelope.message,
        code: envelope.code,
        statusCode: e.response?.statusCode,
        details: envelope.details,
      );
    }
    return ApiException(_messageForType(e), statusCode: e.response?.statusCode);
  }

  final String message;
  final String? code;
  final int? statusCode;
  final Map<String, dynamic> details;

  bool get isUnauthorized => code == 'unauthorized' || statusCode == 401;

  @override
  String toString() => message;
}

/// The parsed `{"error": {...}}` envelope, or `null` when the body isn't one.
ErrorEnvelope? parseErrorEnvelope(dynamic body) {
  if (body is! Map) return null;
  final error = body['error'];
  if (error is Map) {
    return ErrorEnvelope(
      code: error['code']?.toString(),
      message: error['message']?.toString() ?? 'Request failed',
      details: error['details'] is Map
          ? Map<String, dynamic>.from(error['details'] as Map)
          : const {},
    );
  }
  // A bare string body (proxy error page, plain-text 500) is still readable.
  if (error is String && error.isNotEmpty) return ErrorEnvelope(message: error);
  return null;
}

class ErrorEnvelope {
  const ErrorEnvelope({
    required this.message,
    this.code,
    this.details = const {},
  });

  final String message;
  final String? code;
  final Map<String, dynamic> details;
}

String _messageForType(DioException e) => switch (e.type) {
  DioExceptionType.connectionTimeout ||
  DioExceptionType.sendTimeout ||
  DioExceptionType.receiveTimeout ||
  DioExceptionType.transformTimeout =>
    'Server timed out — is it running and reachable?',
  DioExceptionType.connectionError =>
    'Cannot reach the server (network or URL)',
  DioExceptionType.badCertificate => 'The server certificate was rejected',
  DioExceptionType.cancel => 'Request cancelled',
  DioExceptionType.badResponse =>
    'Server returned ${e.response?.statusCode ?? 'an error'}',
  DioExceptionType.unknown => e.message ?? 'Request failed',
};
