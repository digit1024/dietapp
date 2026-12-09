import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/core/api/api_exception.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

DioException _response({
  required int status,
  required Object? data,
  String path = '/api/v1/meals',
}) {
  final options = RequestOptions(path: path);
  return DioException(
    requestOptions: options,
    type: DioExceptionType.badResponse,
    response: Response(requestOptions: options, statusCode: status, data: data),
  );
}

void main() {
  group('ApiException.fromDioException', () {
    test('reads the {error: {code, message, details}} envelope', () {
      final error = ApiException.fromDioException(
        _response(
          status: 404,
          data: {
            'error': {
              'code': 'not_found',
              'message': 'Meal not found',
              'details': {'id': 99},
            },
          },
        ),
      );
      expect(error.message, 'Meal not found');
      expect(error.code, 'not_found');
      expect(error.statusCode, 404);
      expect(error.details, {'id': 99});
      expect(error.isUnauthorized, isFalse);
      expect(error.toString(), 'Meal not found');
    });

    test('treats code "unauthorized" and status 401 as an expired session', () {
      final byCode = ApiException.fromDioException(
        _response(
          status: 403,
          data: {
            'error': {'code': 'unauthorized', 'message': 'Nope'},
          },
        ),
      );
      expect(byCode.isUnauthorized, isTrue);

      final byStatus = ApiException.fromDioException(
        _response(
          status: 401,
          data: {
            'error': {'code': '401', 'message': 'No token'},
          },
        ),
      );
      expect(byStatus.isUnauthorized, isTrue);
    });

    test('reads the pydantic 422 envelope', () {
      final error = ApiException.fromDioException(
        _response(
          status: 422,
          data: {
            'error': {
              'code': 'validation_error',
              'message': 'Request validation failed',
              'details': {
                'errors': [
                  {
                    'loc': ['body', 'time'],
                    'msg': 'time must be in HH:MM 24-hour format',
                  },
                ],
              },
            },
          },
        ),
      );
      expect(error.code, 'validation_error');
      expect(error.details.containsKey('errors'), isTrue);
    });

    test(
      'falls back to the numeric status when the body is not an envelope',
      () {
        final error = ApiException.fromDioException(
          _response(status: 500, data: 'boom'),
        );
        expect(error.statusCode, 500);
        expect(error.message, 'Server returned 500');
      },
    );

    test('describes a timeout and a connection error in plain words', () {
      final options = RequestOptions(path: '/api/v1/meals');
      final timeout = ApiException.fromDioException(
        DioException(
          requestOptions: options,
          type: DioExceptionType.receiveTimeout,
        ),
      );
      expect(timeout.message, contains('timed out'));

      final unreachable = ApiException.fromDioException(
        DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ),
      );
      expect(unreachable.message, contains('Cannot reach the server'));
      expect(unreachable.statusCode, isNull);
    });
  });

  group('describeError', () {
    test('unwraps the envelope message', () {
      expect(
        describeError(
          _response(
            status: 400,
            data: {
              'error': {
                'code': 'invalid_date',
                'message': 'date must be YYYY-MM-DD',
              },
            },
          ),
        ),
        'date must be YYYY-MM-DD',
      );
    });

    test('still says something useful with no response at all', () {
      expect(
        describeError(
          DioException(
            requestOptions: RequestOptions(path: '/healthz'),
            type: DioExceptionType.connectionTimeout,
          ),
        ),
        contains('timed out'),
      );
    });
  });

  group('parseErrorEnvelope', () {
    test('returns null for bodies that are not the envelope', () {
      expect(parseErrorEnvelope(null), isNull);
      expect(
        parseErrorEnvelope({'success': false, 'error': 'old shape'})?.message,
        'old shape',
      );
      expect(parseErrorEnvelope({'message': 'nope'}), isNull);
      expect(parseErrorEnvelope([1, 2]), isNull);
    });
  });
}
