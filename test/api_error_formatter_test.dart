import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/translation/api_error_formatter.dart';

void main() {
  group('ApiErrorFormatter', () {
    test('shows deprecated model message and provider replacement hint', () {
      final error = DioException(
        requestOptions: RequestOptions(path: '/chat/completions'),
        response: Response(
          requestOptions: RequestOptions(path: '/chat/completions'),
          statusCode: 404,
          data: {
            'error': {
              'code': 404,
              'status': 'NOT_FOUND',
              'message': 'This model models/gemini-2.5-flash is no longer available to new users. Please update your code to use models/gemini-3.5-flash-lite.',
            },
          },
        ),
      );
      final result = ApiErrorFormatter.format(error, modelId: 'models/gemini-2.5-flash');
      expect(result, contains('HTTP 404'));
      expect(result, contains('NOT_FOUND'));
      expect(result, contains('models/gemini-3.5-flash-lite'));
      expect(result, contains('替代模型不等于免费模型'));
      expect(ApiErrorFormatter.suggestedModel(error), 'models/gemini-3.5-flash-lite');
    });

    test('returns null when provider gives no replacement model', () {
      final error = DioException(
        requestOptions: RequestOptions(path: '/chat/completions'),
        response: Response(
          requestOptions: RequestOptions(path: '/chat/completions'),
          statusCode: 401,
          data: {'error': {'message': 'Invalid API key'}},
        ),
      );
      expect(ApiErrorFormatter.suggestedModel(error), isNull);
    });

    test('explains rate limit and quota errors', () {
      final error = DioException(
        requestOptions: RequestOptions(path: '/chat/completions'),
        response: Response(
          requestOptions: RequestOptions(path: '/chat/completions'),
          statusCode: 429,
          data: {'error': {'message': 'Quota exceeded'}},
        ),
      );
      final result = ApiErrorFormatter.format(error, modelId: 'some-model');
      expect(result, contains('HTTP 429'));
      expect(result, contains('额度耗尽'));
    });
  });
}