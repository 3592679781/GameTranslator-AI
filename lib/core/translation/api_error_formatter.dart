import 'package:dio/dio.dart';

/// Converts provider errors into actionable, user-facing diagnostics.
class ApiErrorFormatter {
  /// Extracts a replacement model ID explicitly suggested by the provider.
  static String? suggestedModel(Object error) {
    if (error is! DioException) return null;
    final body = error.response?.data;
    final root = body is Map ? body : const <Object?, Object?>{};
    final nested = root['error'];
    final detail = nested is Map ? nested : root;
    final message = detail['message']?.toString() ?? detail['detail']?.toString() ?? (body is String ? body : '');
    final matches = RegExp(r'models/[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*')
        .allMatches(message)
        .map((match) => match.group(0)!)
        .toList();
    return matches.isEmpty ? null : matches.last;
  }

  static String format(Object error, {required String modelId}) {
    if (error is! DioException) return error.toString();
    final response = error.response;
    final statusCode = response?.statusCode;
    final body = response?.data;
    final root = body is Map ? body : const <Object?, Object?>{};
    final nested = root['error'];
    final detail = nested is Map ? nested : root;
    final message = detail['message']?.toString().trim() ??
        detail['detail']?.toString().trim() ??
        (body is String && body.trim().isNotEmpty ? body : null) ??
        error.message ?? '网络请求失败';
    final code = detail['status']?.toString().trim();
    final providerCode = detail['code']?.toString().trim();
    final status = [if (statusCode != null) 'HTTP $statusCode', if (code != null && code.isNotEmpty) code, if (providerCode != null && providerCode.isNotEmpty && providerCode != code) 'code=$providerCode'].join(' / ');
    final lower = message.toLowerCase();
    final unavailable = statusCode == 404 || code == 'NOT_FOUND' ||
        lower.contains('no longer available') || lower.contains('not found');
    final lines = <String>[
      if (status.isNotEmpty) status,
      '模型：$modelId',
      '服务商原始提示：$message',
    ];
    if (unavailable) {
      final suggestion = RegExp(r'models/[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*').firstMatch(message)?.group(0);
      lines.add('原因：模型可能已下线、未向当前账号开放，或模型 ID/接口路径不正确。');
      if (suggestion != null) lines.add('服务商建议替代模型 ID：$suggestion');
      lines.add('处理：将模型 ID 更新为服务商建议值后重新测试；若仍失败，检查该模型是否对当前 API Key、地区和 API 类型开放。');
      lines.add('免费层提示：替代模型不等于免费模型。是否有免费额度取决于账号资格、地区、当前配额及服务商政策，请以控制台为准。');
    } else if (statusCode == 401) {
      lines.add('处理：检查 API Key 是否正确、是否过期，以及密钥是否属于当前 Base URL 对应的服务商。');
    } else if (statusCode == 403) {
      if (providerCode == 'AllocationQuota.FreeTierOnly' ||
          lower.contains('freetieronly') ||
          lower.contains('free tier quota')) {
        lines.add('原因：服务商已停止本次请求，通常是该模型的免费额度耗尽或触发“免费额度用完即停”。');
        lines.add('处理：查看模型免费额度和有效期；如果不希望产生费用，不要关闭用完即停。可切换到另一套仍有免费额度的接口继续未完成批次。');
      } else {
        lines.add('处理：检查模型权限、项目/工作空间权限、API Key 与 Base URL 是否属于同一地域，以及地区限制和账单状态。');
      }
    } else if (statusCode == 429) {
      lines.add('处理：可能触发速率限制或额度耗尽；稍后重试、降低并发，或检查账号剩余额度。');
    } else if (statusCode != null && statusCode >= 500) {
      lines.add('处理：服务商暂时异常；稍后重试，或切换到另一套可用接口配置。');
    } else if (statusCode == 404) {
      lines.add('处理：检查 Base URL、API 路径和模型 ID。');
    }
    return lines.join('\n');
  }
}