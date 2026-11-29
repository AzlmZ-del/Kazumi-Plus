import 'package:dio/dio.dart';
import 'package:kazumi/request/core/network_error_mapper.dart';
import 'package:kazumi/request/core/network_exception.dart';
import 'package:kazumi/services/plugin/api_rule_strategy.dart';
import 'package:kazumi/services/plugin/rule_engine_models.dart';

Future<String> pluginTestErrorMessage(
  Object? error, {
  String fallback = '规则测试失败，请检查规则配置后重试。',
}) async {
  switch (error) {
    case NoResultException(:final pluginName):
      return '$pluginName 未搜索到结果，请更换关键词或检查搜索规则。';
    case CaptchaRequiredException(:final pluginName):
      return '$pluginName 需要验证码验证，请先打开站点完成验证后重试。';
    case RuleAuthRequiredException(:final pluginName):
      return '$pluginName 需要登录，请先配置规则的登录信息。';
    case RuleAuthFailedException(
      :final pluginName,
      :final badCredentials,
      :final cause,
    ):
      final reason = badCredentials
          ? '账号或密码不正确，请检查登录信息。'
          : await pluginTestErrorMessage(cause, fallback: '请检查登录配置或稍后重试。');
      return '$pluginName 登录失败：$reason';
    case SearchErrorException(:final pluginName, :final cause):
      final reason = await pluginTestErrorMessage(
        cause,
        fallback: '请检查搜索规则和站点是否可用。',
      );
      return '$pluginName 搜索失败：$reason';
    case ChapterErrorException(:final pluginName, :final cause):
      final reason = await pluginTestErrorMessage(
        cause,
        fallback: '请检查选集规则和番剧链接。',
      );
      return '$pluginName 获取播放线路失败：$reason';
    case DioException():
      return _networkMessage(await NetworkErrorMapper.mapException(error));
    case NetworkException():
      return _networkMessage(error);
    case ApiRuleFormatException():
      return 'API 规则配置或响应格式有误，请检查字段映射和 JSONPath。';
    case FormatException():
      return '规则或响应格式有误，请检查规则配置及站点返回内容。';
    default:
      return fallback;
  }
}

String _networkMessage(NetworkException error) => error.statusCode == null
    ? error.message
    : '${error.message}（HTTP ${error.statusCode}）';
