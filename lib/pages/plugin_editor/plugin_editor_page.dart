import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_modular/flutter_modular.dart';

import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/pages/plugin_editor/rule_management_widgets.dart';
import 'package:kazumi/pages/plugin_editor/editor_form_widgets.dart';
import 'package:kazumi/plugins/anti_crawler_config.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/plugins/plugins_controller.dart';
import 'package:kazumi/request/config/api_endpoints.dart';
import 'package:kazumi/services/plugin/api_rule_engine.dart';
import 'package:kazumi/services/plugin/plugin_credentials_store.dart';

abstract final class _RuleEditorText {
  static const pageTitle = '规则编辑器';
  static const testRule = '测试规则';
  static const save = '保存';

  static const modeXPath = RuleModeText.xpath;
  static const modeApi = RuleModeText.api;
  static const methodGet = 'GET';
  static const methodPost = 'POST';
  static const bodyTypeNone = '无';
  static const bodyTypeJson = 'JSON';
  static const bodyTypeForm = '表单';
  static const formatNested = '嵌套 JSON';
  static const formatDelimited = '分隔字符串';

  static const legacyParser = '简易解析';
  static const legacyParserDesc = '使用简易解析器而不是现代解析器';
  static const adBlocker = '广告过滤';
  static const adBlockerDesc = '启用 HLS 广告过滤';

  static const antiCrawlerEnable = '启用反反爬虫';
  static const antiCrawlerEnableDesc = '检索失败时显示验证码验证按钮而非重试';
  static const captchaTypeLabel = '验证类型';
  static const captchaTypeImage = '图片验证码';
  static const captchaTypeAutoClick = '自动点击';
  static const captchaTypeScript = '自定义脚本';
  static const captchaTypeImageDesc = '展示验证码图片，由用户手动输入';
  static const captchaTypeAutoClickDesc = '检测到验证按钮后自动模拟点击';
  static const captchaTypeScriptDesc = '加载页面后执行规则内的验证脚本';
  static const captchaTypeUnknownDesc = '未知验证类型';
  static const captchaDetectTypeLabel = '验证页检测方式';
  static const captchaDetectTypeDesc = '优先使用该标记判断搜索响应是否为验证页';
  static const captchaDetectText = '文本';
  static const captchaDetectRegex = '正则';
  static const captchaDetectValueHintText = '身份验证';
  static const captchaDetectValueHintRegex = '身份验证|smart_verify';
  static const captchaDetectValueHintXPath = '//button[@id="verify"]';
  static const captchaImageHint = '//img[@class="captcha"]';
  static const captchaInputHint = '//input[@name="captcha"]';
  static const captchaButtonHint = '//button[@type="submit"]';
  static const captchaScriptHint =
      'KazumiCaptcha.log("ready"); KazumiCaptcha.done();';

  static const sectionBasic = '基本信息';
  static const sectionSearch = '搜索规则';
  static const sectionChapter = '选集规则';
  static const sectionAuth = '登录';
  static const sectionAuthDesc = '定义如何用本机保存的账号换取令牌';
  static const authNotEnabledDesc =
      '启用后，播放或检索时会先用账号登录，再把令牌附到请求头。账号填在本页最上方的「站点账号」里，只保存在本机。';
  static const authEnable = '启用登录';
  static const authEnableDesc = '声明该规则的登录流程';
  static const groupLoginRequest = '登录请求';
  static const groupToken = '令牌';
  static const authLoginUrl = '登录接口地址（URL）';
  static const authLoginHeaders = '登录请求头（JSON）';
  static const authLoginQuery = '登录查询参数（JSON）';
  static const authLoginBodyType = '登录请求体类型';
  static const authLoginBody = '登录请求体（JSON）';
  static const authLoginBodyHelper = '可用变量：@username、@password。';
  static const authRefreshUrl = '刷新接口地址（可选）';
  static const authManualRefreshUrl = '刷新接口地址（URL，必填）';
  static const authRefreshUrlHelper = '访问令牌到期或被拒绝时调用，留空则不自动刷新。';
  static const authManualRefreshUrlHelper =
      '使用本机保存的刷新令牌换取新令牌；保存规则前需完成此配置，保存令牌不代表接口已验证。';
  static const authRefreshQueryHelper =
      '@refreshToken 只能放在刷新请求头或请求体中，不能放在接口地址或查询参数中。';
  static const authManualAccessPath = '新访问令牌路径（JSONPath）';
  static const authManualRefreshPath = '新刷新令牌路径（JSONPath，可选）';
  static const authManualRefreshPathHelper =
      r'从刷新响应提取新的刷新令牌，如 $.refresh_token；留空或响应未返回时保留本机原值。';
  static const authRefreshHeaders = '刷新请求头（JSON）';
  static const authRefreshQuery = '刷新查询参数（JSON）';
  static const authRefreshBodyType = '刷新请求体类型';
  static const authRefreshBody = '刷新请求体（JSON）';
  static const authRefreshBodyHelper = '可用变量：@refreshToken。';
  static const authRefreshTokenPath = '刷新令牌路径（JSONPath）';
  static const authRefreshTokenPathHelper =
      r'从登录及刷新响应中读取新的刷新令牌，如 $.refresh_token；留空或响应未返回时保留现有令牌。';
  static const authModeAccount = '账号密码';
  static const authModeManual = '手动填写';
  static const authAccessToken = '访问令牌（accessToken）';
  static const authRefreshToken = '刷新令牌（refreshToken）';
  static const authRefreshAccessTokenPath = '刷新访问令牌路径（JSONPath）';
  static const authTokenPath = '令牌路径（JSONPath）';
  static const authTokenPathHelper = '从登录响应中读取令牌的位置，如 \$.data.token。';
  static const authTokenHeader = '令牌请求头名称';
  static const authTokenPrefix = '令牌前缀';
  static const authTokenPrefixHelper = '例如「Bearer 」（末尾有一个空格）。令牌已自带前缀时留空。';
  static const advancedOptions = '高级选项';
  static const groupBehavior = '行为设置';
  static const groupNetwork = '网络设置';
  static const groupAntiCrawler = '反反爬虫';

  static const ruleName = '规则名称';
  static const ruleVersion = '规则版本';
  static const baseUrl = '基础地址（URL）';
  static const searchRuleType = '搜索规则类型';
  static const chapterRuleType = '选集规则类型';

  static const searchUrl = '搜索地址（URL）';
  static const searchListXPath = '搜索结果列表（XPath）';
  static const itemNameXPath = '条目名称（XPath）';
  static const itemLinkXPath = '条目链接（XPath）';
  static const roadListXPath = '播放线路列表（XPath）';
  static const roadListXPathHelper = '按文档顺序取线路；反序前缀 - 只对下面的剧集列表生效，写在这里会被忽略。';
  static const episodeListXPath = '剧集列表（XPath）';
  static const episodeListXPathHelper = '按文档顺序取剧集；站点若把最新集排在最前，在表达式最前面加 - 反序。';
  static const roadNameXPath = '线路名称列表（XPath，可选）';
  static const roadNameXPathHelper = '按出现顺序对应上面的播放线路；留空则显示“播放线路1、2、3…”';

  static const searchMethod = '搜索请求方法';
  static const searchRequestUrl = '搜索请求地址（URL）';
  static const searchHeaders = '搜索请求头（JSON）';
  static const searchQuery = '搜索查询参数（JSON）';
  static const searchBodyType = '搜索请求体类型';
  static const searchBody = '搜索请求体（JSON）';
  static const searchListPath = '搜索结果列表路径（JSONPath）';
  static const itemNamePath = '条目名称路径（JSONPath，相对条目）';
  static const itemSourcePath = '条目来源路径（JSONPath，相对条目）';
  static const detailPageUrl = '详情页地址模板（URL，可选）';
  static const detailPageUrlHelper = '@source 替换为条目来源，如 https://site/GV@source';

  static const chapterMethod = '选集请求方法';
  static const chapterRequestUrl = '选集请求地址（URL）';
  static const chapterHeaders = '选集请求头（JSON）';
  static const chapterQuery = '选集查询参数（JSON）';
  static const chapterBodyType = '选集请求体类型';
  static const chapterBody = '选集请求体（JSON）';
  static const chapterResponseFormat = '选集响应格式';
  static const roadListPath = '播放线路列表路径（JSONPath，留空表示单线路）';
  static const roadNamePath = '线路名称路径（JSONPath，相对线路）';
  static const episodeListPath = '剧集列表路径（JSONPath，相对线路）';
  static const episodeListPathHelper = '按数组顺序取剧集；站点若把最新集排在最前，在路径最前面加 - 反序。';
  static const episodeNamePath = '剧集名称路径（JSONPath，相对剧集）';
  static const playbackEntryPath = '播放入口地址路径（JSONPath，使用播放页地址模板时可留空）';
  static const playbackEntryPathHelper = '从剧集对象读取交给 WebView 的地址，可以是播放页面或媒体直链。';
  static const roadNamesPath = '线路名称串路径（JSONPath）';
  static const roadEpisodesPath = '线路剧集串路径（JSONPath）';
  static const roadEpisodesPathHelper = '每条线路内按顺序取剧集；站点若把最新集排在最前，在路径最前面加 - 反序。';
  static const roadSeparator = '线路分隔符';
  static const episodeSeparator = '剧集分隔符';
  static const fieldSeparator = '名称与地址分隔符';
  static const responseVariables = '响应变量（JSON：变量名 → JSONPath）';
  static const playVariables = '播放请求变量（JSON：变量名 → JSONPath）';
  static const playVariablesHelper =
      '从当前剧集和线路的原始 JSON 节点提取标量；路径以 {episode, road} 为根。请求模板中的 @变量名 会保留原始 JSON 类型。';
  static const playPageUrl = '播放页地址模板（URL，可选）';
  static const playPageUrlHelper =
      '可用变量：@source、@episodeUrl、'
      '@roadIndex/@episodeIndex（从 0 起）、@roadNumber/@episodeNumber（从 1 起）'
      '及响应变量。';
  static const playPageQuery = '播放页查询参数（JSON）';
  static const playPageQueryHelper = '与地址模板可用变量相同，合并进最终 URL 的查询参数。';

  static const playApiEnable = '启用播放接口';
  static const playApiEnableDesc = '用接口把剧集地址换成分集媒体地址，例如站点在响应里下发签名直链';
  static const playApiNotEnabledDesc = '未启用时，剧集地址直接交给 WebView 解析。';
  static const groupPlayApi = '播放接口';
  static const playApiUrl = '播放接口地址（URL，可选）';
  static const playApiUrlHelper = '留空表示剧集地址本身就是接口地址。可用变量：@episodeUrl。';
  static const playApiHeaders = '播放请求头（JSON）';
  static const playApiQuery = '播放查询参数（JSON）';
  static const playApiBodyType = '播放请求体类型';
  static const playApiBody = '播放请求体（JSON）';
  static const playApiBodyHelper = '可用变量：@episodeUrl。';
  static const playApiUrlPath = '媒体地址路径（JSONPath）';
  static const playApiUrlPathHelper = '从播放接口响应里读取媒体地址，如 \$.playUrl。';

  static const userAgent = '用户代理（User-Agent）';
  static const directConnection = '直连（不走代理）';
  static const directConnectionDesc = '该规则的搜索、详情、选集与播放请求全部绕过代理直连目标站点';
  static const userAgentHelper = '用于搜索、章节、播放、下载与验证 WebView。留空则由内置 UA 池随机选取。';
  static const referer = '播放请求来源（Referer）';
  static const refererHelper = '仅用于播放器和下载器。';

  static const authLoginMethod = '登录请求方法';

  static const captchaDetectValue = '验证页检测值';
  static const captchaDetectValueHelper = '留空时使用验证码图片或验证按钮的 XPath 进行检测。';
  static const captchaImage = '验证码图片（XPath）';
  static const captchaInput = '验证码输入框（XPath）';
  static const captchaSubmitButton = '验证提交按钮（XPath）';
  static const verifyButton = '验证按钮（XPath）';
  static const captchaScript = '验证脚本（JavaScript）';
  static const captchaScriptHelper =
      '可调用 KazumiCaptcha.log、clicked、done 和 fail。';
}

class PluginEditorPage extends StatefulWidget {
  const PluginEditorPage({
    super.key,
    required this.plugin,
    required this.controller,
  });

  final Plugin plugin;
  final PluginsController controller;

  @override
  State<PluginEditorPage> createState() => _PluginEditorPageState();
}

class _PluginEditorPageState extends State<PluginEditorPage> {
  PluginsController get pluginsController => widget.controller;
  final _formScroll = ScrollController();
  int _section = 0;
  bool _saving = false;
  String? _editorError;
  final TextEditingController nameController = TextEditingController();
  final TextEditingController versionController = TextEditingController();
  final TextEditingController userAgentController = TextEditingController();
  final TextEditingController baseURLController = TextEditingController();
  final TextEditingController searchURLController = TextEditingController();
  final TextEditingController searchListController = TextEditingController();
  final TextEditingController searchNameController = TextEditingController();
  final TextEditingController searchResultController = TextEditingController();
  final TextEditingController chapterRoadsController = TextEditingController();
  final TextEditingController chapterResultController = TextEditingController();
  final TextEditingController chapterRoadNameController =
      TextEditingController();
  final TextEditingController refererController = TextEditingController();
  final TextEditingController searchApiURLController = TextEditingController();
  final TextEditingController searchApiHeadersController =
      TextEditingController();
  final TextEditingController searchApiQueryController =
      TextEditingController();
  final TextEditingController searchApiBodyController = TextEditingController();
  final TextEditingController searchApiListPathController =
      TextEditingController();
  final TextEditingController searchApiNamePathController =
      TextEditingController();
  final TextEditingController searchApiSourcePathController =
      TextEditingController();
  final TextEditingController searchApiSourceTemplateController =
      TextEditingController();
  final TextEditingController chapterApiURLController = TextEditingController();
  final TextEditingController chapterApiHeadersController =
      TextEditingController();
  final TextEditingController chapterApiQueryController =
      TextEditingController();
  final TextEditingController chapterApiBodyController =
      TextEditingController();
  final TextEditingController chapterApiRoadsPathController =
      TextEditingController();
  final TextEditingController chapterApiRoadNamePathController =
      TextEditingController();
  final TextEditingController chapterApiEpisodesPathController =
      TextEditingController();
  final TextEditingController chapterApiEpisodeNamePathController =
      TextEditingController();
  final TextEditingController chapterApiEpisodeURLPathController =
      TextEditingController();
  final TextEditingController chapterApiRoadNamesPathController =
      TextEditingController();
  final TextEditingController chapterApiRoadEpisodesPathController =
      TextEditingController();
  final TextEditingController chapterApiRoadSeparatorController =
      TextEditingController();
  final TextEditingController chapterApiEpisodeSeparatorController =
      TextEditingController();
  final TextEditingController chapterApiFieldSeparatorController =
      TextEditingController();
  final TextEditingController chapterApiVariablesController =
      TextEditingController();
  final TextEditingController chapterApiPlayVariablesController =
      TextEditingController();
  final TextEditingController chapterApiPageURLController =
      TextEditingController();
  final TextEditingController chapterApiPageQueryController =
      TextEditingController();
  final TextEditingController playApiURLController = TextEditingController();
  final TextEditingController playApiHeadersController =
      TextEditingController();
  final TextEditingController playApiQueryController = TextEditingController();
  final TextEditingController playApiBodyController = TextEditingController();
  final TextEditingController playApiUrlPathController =
      TextEditingController();
  String playApiMethod = 'GET';
  String playApiBodyType = ApiBodyType.none;
  bool _playApiEnabled = false;
  final TextEditingController authLoginURLController = TextEditingController();
  final TextEditingController authLoginHeadersController =
      TextEditingController();
  final TextEditingController authLoginQueryController =
      TextEditingController();
  final TextEditingController authLoginBodyController = TextEditingController();
  final TextEditingController authRefreshURLController =
      TextEditingController();
  final TextEditingController authRefreshHeadersController =
      TextEditingController();
  final TextEditingController authRefreshQueryController =
      TextEditingController();
  final TextEditingController authRefreshBodyController =
      TextEditingController();
  final TextEditingController authRefreshTokenPathController =
      TextEditingController(text: ApiAuthConfig.defaultRefreshTokenPath);
  final TextEditingController authRefreshAccessTokenPathController =
      TextEditingController();
  final TextEditingController accessTokenController = TextEditingController();
  final TextEditingController refreshTokenController = TextEditingController();
  bool manualAuth = false;
  bool _accessTokenObscured = true;
  bool _refreshTokenObscured = true;
  final TextEditingController authTokenPathController = TextEditingController(
    text: ApiAuthConfig.defaultTokenPath,
  );
  final TextEditingController authTokenHeaderController = TextEditingController(
    text: ApiAuthConfig.defaultHeaderName,
  );
  final TextEditingController authTokenPrefixController =
      TextEditingController();
  String authLoginMethod = 'POST';
  String authLoginBodyType = ApiBodyType.json;
  String authRefreshMethod = 'POST';
  String authRefreshBodyType = ApiBodyType.json;
  bool authEnabled = false;
  bool _loginChecking = false;
  String? _loginResult;

  /// Site accounts: one stored per rule, keyed by rule name.
  final PluginCredentialsStore _accountStore = PluginCredentialsStore.instance;
  final TextEditingController accountController = TextEditingController();
  final TextEditingController passwordController = TextEditingController();
  bool _passwordObscured = true;
  String searchMode = RuleMode.xpath;
  String chapterMode = RuleMode.xpath;
  String searchApiMethod = 'GET';
  String searchApiBodyType = ApiBodyType.none;
  String chapterApiMethod = 'GET';
  String chapterApiBodyType = ApiBodyType.none;
  String chapterApiFormat = ApiChapterFormat.nested;
  // Preserve legacy fields that the editor no longer exposes.
  late String _api;
  late String _type;
  late bool _muliSources;
  late bool _useWebview;
  late bool _useNativePlayer;
  bool usePost = false;
  bool useLegacyParser = false;
  bool adBlocker = false;
  bool directConnection = false;

  /// Whether the user toggled direct connection in this editor. Written back
  /// to the Plugin on save; update-source merging uses it to decide whether the
  /// local value wins or the source is followed.
  bool directConnectionUserOverridden = false;

  final TextEditingController captchaImageController = TextEditingController();
  final TextEditingController captchaInputController = TextEditingController();
  final TextEditingController captchaButtonController = TextEditingController();
  final TextEditingController captchaDetectValueController =
      TextEditingController();
  final TextEditingController captchaScriptController = TextEditingController();
  bool antiCrawlerEnabled = false;
  int captchaType = CaptchaType.imageCaptcha;
  int captchaDetectType = CaptchaDetectType.xpath;

  static const List<ButtonSegment<String>> _ruleModeSegments = [
    ButtonSegment(
      value: RuleMode.xpath,
      label: Text(_RuleEditorText.modeXPath),
    ),
    ButtonSegment(value: RuleMode.api, label: Text(_RuleEditorText.modeApi)),
  ];

  static const List<ButtonSegment<String>> _methodSegments = [
    ButtonSegment(value: 'GET', label: Text(_RuleEditorText.methodGet)),
    ButtonSegment(value: 'POST', label: Text(_RuleEditorText.methodPost)),
  ];

  static const List<ButtonSegment<String>> _bodyTypeSegments = [
    ButtonSegment(
      value: ApiBodyType.none,
      label: Text(_RuleEditorText.bodyTypeNone),
    ),
    ButtonSegment(
      value: ApiBodyType.json,
      label: Text(_RuleEditorText.bodyTypeJson),
    ),
    ButtonSegment(
      value: ApiBodyType.form,
      label: Text(_RuleEditorText.bodyTypeForm),
    ),
  ];

  List<ButtonSegment<String>> get _requestBodyTypeSegments => [
    ..._bodyTypeSegments,
    if (widget.plugin.grpc != null)
      const ButtonSegment(value: ApiBodyType.protobuf, label: Text('protobuf')),
    if (widget.plugin.protobufHttp != null)
      const ButtonSegment(
        value: ApiBodyType.protobufHttp,
        label: Text('protobuf HTTP'),
      ),
  ];

  List<ButtonSegment<String>> get _authBodyTypeSegments => [
    ..._bodyTypeSegments,
    if (widget.plugin.grpc != null)
      const ButtonSegment(value: ApiBodyType.protobuf, label: Text('protobuf')),
  ];

  bool _isNativeRequest(String bodyType) =>
      (widget.plugin.grpc != null && bodyType == ApiBodyType.protobuf) ||
      (widget.plugin.protobufHttp != null &&
          bodyType == ApiBodyType.protobufHttp);

  @override
  void initState() {
    super.initState();
    final Plugin plugin = widget.plugin;
    _api = plugin.api;
    _type = plugin.type;
    nameController.text = plugin.name;
    versionController.text = plugin.version;
    userAgentController.text = plugin.userAgent;
    baseURLController.text = plugin.baseUrl;
    searchURLController.text = plugin.searchURL;
    searchListController.text = plugin.searchList;
    searchNameController.text = plugin.searchName;
    searchResultController.text = plugin.searchResult;
    chapterRoadsController.text = plugin.chapterRoads;
    chapterResultController.text = plugin.chapterResult;
    chapterRoadNameController.text = plugin.chapterRoadName;
    refererController.text = plugin.referer;
    searchMode = plugin.searchMode;
    chapterMode = plugin.chapterMode;
    searchApiMethod = plugin.searchApiConfig.request.method;
    searchApiBodyType = plugin.searchApiConfig.request.bodyType;
    searchApiURLController.text = plugin.searchApiConfig.request.url;
    searchApiHeadersController.text = _prettyJson(
      plugin.searchApiConfig.request.headers,
    );
    searchApiQueryController.text = _prettyJson(
      plugin.searchApiConfig.request.query,
    );
    searchApiBodyController.text = _prettyJson(
      plugin.searchApiConfig.request.body,
    );
    searchApiListPathController.text = plugin.searchApiConfig.listPath;
    searchApiNamePathController.text = plugin.searchApiConfig.namePath;
    searchApiSourcePathController.text = plugin.searchApiConfig.sourcePath;
    searchApiSourceTemplateController.text =
        plugin.searchApiConfig.sourceTemplate;
    chapterApiMethod = plugin.chapterApiConfig.request.method;
    chapterApiBodyType = plugin.chapterApiConfig.request.bodyType;
    chapterApiFormat = plugin.chapterApiConfig.format;
    chapterApiURLController.text = plugin.chapterApiConfig.request.url;
    chapterApiHeadersController.text = _prettyJson(
      plugin.chapterApiConfig.request.headers,
    );
    chapterApiQueryController.text = _prettyJson(
      plugin.chapterApiConfig.request.query,
    );
    chapterApiBodyController.text = _prettyJson(
      plugin.chapterApiConfig.request.body,
    );
    chapterApiRoadsPathController.text = plugin.chapterApiConfig.roadsPath;
    chapterApiRoadNamePathController.text =
        plugin.chapterApiConfig.roadNamePath;
    chapterApiEpisodesPathController.text =
        plugin.chapterApiConfig.episodesPath;
    chapterApiEpisodeNamePathController.text =
        plugin.chapterApiConfig.episodeNamePath;
    chapterApiEpisodeURLPathController.text =
        plugin.chapterApiConfig.episodeUrlPath;
    chapterApiRoadNamesPathController.text =
        plugin.chapterApiConfig.roadNamesPath;
    chapterApiRoadEpisodesPathController.text =
        plugin.chapterApiConfig.roadEpisodesPath;
    chapterApiRoadSeparatorController.text =
        plugin.chapterApiConfig.roadSeparator;
    chapterApiEpisodeSeparatorController.text =
        plugin.chapterApiConfig.episodeSeparator;
    chapterApiFieldSeparatorController.text =
        plugin.chapterApiConfig.fieldSeparator;
    chapterApiVariablesController.text = _prettyJson(
      plugin.chapterApiConfig.variables,
    );
    chapterApiPlayVariablesController.text = _prettyJson(
      plugin.chapterApiConfig.play?.variables ?? const <String, String>{},
    );
    chapterApiPageURLController.text =
        plugin.chapterApiConfig.episodePage?.url ?? '';
    chapterApiPageQueryController.text = _prettyJson(
      plugin.chapterApiConfig.episodePage?.query ?? const <String, dynamic>{},
    );
    final play = plugin.chapterApiConfig.play;
    _playApiEnabled = play != null;
    playApiMethod = play?.request.method ?? 'GET';
    playApiBodyType = play?.request.bodyType ?? ApiBodyType.none;
    playApiURLController.text = play?.request.url ?? '';
    playApiHeadersController.text = _prettyJson(
      play?.request.headers ?? const <String, dynamic>{},
    );
    playApiQueryController.text = _prettyJson(
      play?.request.query ?? const <String, dynamic>{},
    );
    playApiBodyController.text = _prettyJson(play?.request.body);
    playApiUrlPathController.text =
        play?.urlPath ?? ApiPlayConfig.defaultUrlPath;
    _muliSources = plugin.muliSources;
    _useWebview = plugin.useWebview;
    _useNativePlayer = plugin.useNativePlayer;
    usePost = plugin.usePost;
    useLegacyParser = plugin.useLegacyParser;
    adBlocker = plugin.adBlocker;
    directConnection = plugin.directConnection;
    final auth = plugin.auth;
    authEnabled = auth?.enabled ?? false;
    manualAuth = auth != null && auth.login.url.trim().isEmpty &&
        auth.refresh != null && auth.refresh!.url.trim().isNotEmpty;
    authLoginMethod = auth?.login.method ?? 'POST';
    authLoginBodyType = auth?.login.bodyType ?? ApiBodyType.json;
    authLoginURLController.text = auth?.login.url ?? '';
    authLoginHeadersController.text = _prettyJson(
      auth?.login.headers ?? const <String, dynamic>{},
    );
    authLoginQueryController.text = _prettyJson(
      auth?.login.query ?? const <String, dynamic>{},
    );
    authLoginBodyController.text = _prettyJson(auth?.login.body);
    final refresh = auth?.refresh;
    authRefreshMethod = refresh?.method ?? 'POST';
    authRefreshBodyType = refresh?.bodyType ?? ApiBodyType.json;
    authRefreshURLController.text = refresh?.url ?? '';
    authRefreshHeadersController.text = _prettyJson(
      refresh?.headers ?? const <String, dynamic>{},
    );
    authRefreshQueryController.text = _prettyJson(
      refresh?.query ?? const <String, dynamic>{},
    );
    authRefreshBodyController.text = _prettyJson(refresh?.body);
    authRefreshTokenPathController.text =
        auth?.refreshTokenPath ?? ApiAuthConfig.defaultRefreshTokenPath;
    final refreshAccessPath = auth?.refreshAccessTokenPath ?? '';
    authRefreshAccessTokenPathController.text =
        manualAuth && refreshAccessPath.trim().isEmpty
        ? (auth?.tokenPath ?? ApiAuthConfig.defaultTokenPath)
        : refreshAccessPath;
    authTokenPathController.text =
        auth?.tokenPath ?? ApiAuthConfig.defaultTokenPath;
    authTokenHeaderController.text =
        auth?.headerName ?? ApiAuthConfig.defaultHeaderName;
    authTokenPrefixController.text = auth?.tokenPrefix ?? '';
    accountController.text = _accountStore.usernameFor(plugin.name) ?? '';
    passwordController.text = _accountStore.passwordFor(plugin.name) ?? '';
    antiCrawlerEnabled = plugin.antiCrawlerConfig.enabled;
    captchaType = plugin.antiCrawlerConfig.captchaType;
    captchaImageController.text = plugin.antiCrawlerConfig.captchaImage;
    captchaInputController.text = plugin.antiCrawlerConfig.captchaInput;
    captchaButtonController.text = plugin.antiCrawlerConfig.captchaButton;
    captchaDetectType = plugin.antiCrawlerConfig.captchaDetectType;
    captchaDetectValueController.text =
        plugin.antiCrawlerConfig.captchaDetectValue;
    captchaScriptController.text = plugin.antiCrawlerConfig.captchaScript;
  }

  @override
  void dispose() {
    _formScroll.dispose();
    nameController.dispose();
    versionController.dispose();
    userAgentController.dispose();
    baseURLController.dispose();
    searchURLController.dispose();
    searchListController.dispose();
    searchNameController.dispose();
    searchResultController.dispose();
    chapterRoadsController.dispose();
    chapterResultController.dispose();
    chapterRoadNameController.dispose();
    refererController.dispose();
    searchApiURLController.dispose();
    searchApiHeadersController.dispose();
    searchApiQueryController.dispose();
    searchApiBodyController.dispose();
    searchApiListPathController.dispose();
    searchApiNamePathController.dispose();
    searchApiSourcePathController.dispose();
    searchApiSourceTemplateController.dispose();
    chapterApiURLController.dispose();
    chapterApiHeadersController.dispose();
    chapterApiQueryController.dispose();
    chapterApiBodyController.dispose();
    chapterApiRoadsPathController.dispose();
    chapterApiRoadNamePathController.dispose();
    chapterApiEpisodesPathController.dispose();
    chapterApiEpisodeNamePathController.dispose();
    chapterApiEpisodeURLPathController.dispose();
    chapterApiRoadNamesPathController.dispose();
    chapterApiRoadEpisodesPathController.dispose();
    chapterApiRoadSeparatorController.dispose();
    chapterApiEpisodeSeparatorController.dispose();
    chapterApiFieldSeparatorController.dispose();
    chapterApiVariablesController.dispose();
    chapterApiPlayVariablesController.dispose();
    chapterApiPageURLController.dispose();
    chapterApiPageQueryController.dispose();
    playApiURLController.dispose();
    playApiHeadersController.dispose();
    playApiQueryController.dispose();
    playApiBodyController.dispose();
    playApiUrlPathController.dispose();
    authLoginURLController.dispose();
    authLoginHeadersController.dispose();
    authLoginQueryController.dispose();
    authLoginBodyController.dispose();
    authRefreshURLController.dispose();
    authRefreshHeadersController.dispose();
    authRefreshQueryController.dispose();
    authRefreshBodyController.dispose();
    authRefreshTokenPathController.dispose();
    authRefreshAccessTokenPathController.dispose();
    accessTokenController.dispose();
    refreshTokenController.dispose();
    authTokenPathController.dispose();
    authTokenHeaderController.dispose();
    authTokenPrefixController.dispose();
    accountController.dispose();
    passwordController.dispose();
    captchaImageController.dispose();
    captchaInputController.dispose();
    captchaButtonController.dispose();
    captchaDetectValueController.dispose();
    captchaScriptController.dispose();
    super.dispose();
  }

  static String _prettyJson(Object? value) {
    if (value == null) return '';
    if (value is Map && value.isEmpty) return '{}';
    return const JsonEncoder.withIndent('  ').convert(value);
  }

  void _testRule() {
    final editedPlugin = _tryBuildEditedPlugin();
    if (editedPlugin == null) return;
    context.pushNamed('/settings/plugin/test', arguments: editedPlugin);
  }

  /// Runs the plugin login flow against the **currently edited** content, so
  /// the user can verify the flow and the stored account before saving.
  Future<void> _checkLogin() async {
    if (_loginChecking) return;
    final ruleName = nameController.text.trim();
    if (ruleName.isEmpty) {
      setState(() => _loginResult = '请先在「基本」里填写规则名称');
      return;
    }
    final username = accountController.text.trim();
    final password = passwordController.text;
    if (!manualAuth && (username.isEmpty || password.isEmpty)) {
      setState(() => _loginResult = '请先填写账号与密码');
      return;
    }
    late final Plugin editedPlugin;
    if (!manualAuth) {
      try {
        editedPlugin = _buildEditedPlugin();
      } catch (error) {
        _showEditorError(error);
        return;
      }
      if (editedPlugin.auth == null || !editedPlugin.authEnabled) {
        setState(() => _loginResult = '还没有登录流程，先把上面的「启用登录」打开');
        return;
      }
    }
    setState(() {
      _loginChecking = true;
      _loginResult = null;
    });
    try {
      // The login endpoint reads the account from the store by rule name, so
      // persist first and log in afterwards.
      if (manualAuth) {
        final accessToken = accessTokenController.text.trim();
        final refreshToken = refreshTokenController.text.trim();
        if (accessToken.isEmpty && refreshToken.isEmpty &&
            _accountStore.hasToken(ruleName) &&
            (_accountStore.refreshTokenFor(ruleName)?.trim().isNotEmpty ?? false)) {
          setState(() => _loginResult = '已保存令牌，留空不会覆盖');
          return;
        }
        if (accessToken.isEmpty || refreshToken.isEmpty) {
          setState(() => _loginResult = '请同时填写访问令牌与刷新令牌');
          return;
        }
        await _accountStore.saveTokens(
          ruleName,
          token: accessToken,
          refreshToken: refreshToken,
        );
        accessTokenController.clear();
        refreshTokenController.clear();
        if (mounted) {
          setState(() => _loginResult = '令牌已保存到本机，刷新接口尚未验证');
        }
        return;
      }
      await _accountStore.saveCredentials(
        ruleName,
        username: username,
        password: password,
      );
      // The password may have changed, so the old token must be invalidated;
      // otherwise "login succeeded" only means the old token was returned.
      await _accountStore.clearToken(ruleName);
      await editedPlugin.login();
      if (mounted) setState(() => _loginResult = '登录成功，令牌已保存');
    } on RuleAuthRequiredException {
      if (mounted) {
        setState(() => _loginResult = '请先填写账号与密码');
      }
    } on RuleAuthFailedException catch (error) {
      if (mounted) {
        setState(
          () => _loginResult = error.badCredentials
            ? '账号或密码不正确'
              : '登录失败：${error.cause ?? '未知错误'}',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _loginResult = '${manualAuth ? '保存失败' : '登录失败'}：$error');
      }
    } finally {
      if (mounted) setState(() => _loginChecking = false);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final editedPlugin = _tryBuildEditedPlugin();
    if (editedPlugin == null) return;
    setState(() {
      _saving = true;
      _editorError = null;
    });
    try {
      // Accounts are stored separately from the rule: even when saving with
      // login disabled, the filled-in account must survive rather than be lost
      // because "Click to log in" was never pressed.
      final accountName = nameController.text.trim();
      if (manualAuth && authEnabled) {
        final accessToken = accessTokenController.text.trim();
        final refreshToken = refreshTokenController.text.trim();
        final hasExistingPair = _accountStore.hasToken(accountName) &&
            (_accountStore.refreshTokenFor(accountName)?.trim().isNotEmpty ??
                false);
        if (accessToken.isEmpty != refreshToken.isEmpty) {
          throw const FormatException('请同时填写访问令牌与刷新令牌');
        }
        if (accessToken.isNotEmpty && refreshToken.isNotEmpty) {
          await _accountStore.saveTokens(
            accountName,
            token: accessToken,
            refreshToken: refreshToken,
          );
          accessTokenController.clear();
          refreshTokenController.clear();
        } else if (!hasExistingPair) {
          throw const FormatException('请填写访问令牌与刷新令牌');
        }
      }
      final accountUser = accountController.text.trim();
      if (!manualAuth && accountName.isNotEmpty &&
          accountUser.isNotEmpty &&
          passwordController.text.isNotEmpty) {
        await _accountStore.saveCredentials(
          accountName,
          username: accountUser,
          password: passwordController.text,
        );
      }
      await pluginsController.updatePlugin(editedPlugin);
      if (mounted) context.pop();
    } catch (error) {
      _showEditorError(error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SettingsDetailScaffold(
      title: const Text(_RuleEditorText.pageTitle),
      body: SafeArea(
        top: false,
        bottom: false,
        child: SingleChildScrollView(
          controller: _formScroll,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  RulePageIntro(
                    title: widget.plugin.name.isEmpty
                        ? '编写新规则'
                        : widget.plugin.name,
                    description: RuleModeText.summary(
                      searchMode: searchMode,
                      chapterMode: chapterMode,
                    ),
                    icon: Icons.edit_note_rounded,
                  ),
                  const SizedBox(height: 20),
                  if (_editorError != null) ...[
                    Semantics(
                      liveRegion: true,
                      child: Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                            color: colors.errorContainer,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          _editorError!,
                          style: TextStyle(color: colors.onErrorContainer),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  EditorChoiceGroup<int>(
                    value: _section,
                    segments: const [
                      ButtonSegment(value: 0, label: Text('基本')),
                      ButtonSegment(value: 1, label: Text('搜索')),
                      ButtonSegment(value: 2, label: Text('选集')),
                      ButtonSegment(value: 3, label: Text('高级')),
                      ButtonSegment(value: 4, label: Text('登录')),
                    ],
                    onChanged: (value) => setState(() => _section = value),
                  ),
                  const SizedBox(height: 16),
                  _buildCurrentSection(),
                ],
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: Material(
        color: colors.surfaceContainerLow,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Align(
              heightFactor: 1,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: Row(
                  children: [
                  Expanded(
                      child: FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 48),
                        ),
                          onPressed: _saving ? null : _testRule,
                          icon: const Icon(Icons.science_outlined),
                          label: Text(
                              MediaQuery.textScalerOf(context).scale(14) > 20
                                  ? '测试'
                              : _RuleEditorText.testRule,
                        ),
                      ),
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                      child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 48),
                        ),
                          onPressed: _saving ? null : _save,
                          icon: _saving
                              ? const LoadingIndicator(size: 20)
                              : const Icon(Icons.check_rounded),
                        label: Text(_saving ? '保存中' : _RuleEditorText.save),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCurrentSection() {
    if (_section == 3) return _buildAdvancedOptionsCard();
    if (_section == 4) return _buildAuthSectionCard();
    final isSearch = _section == 1;
    return RuleSection(
      key: ValueKey(_section),
      title: switch (_section) {
        0 => _RuleEditorText.sectionBasic,
        1 => _RuleEditorText.sectionSearch,
        _ => _RuleEditorText.sectionChapter,
      },
      icon: switch (_section) {
        0 => Icons.info_outline_rounded,
        1 => Icons.search_rounded,
        _ => Icons.video_library_outlined,
      },
      child: Column(
        spacing: 20,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _section == 0
            ? [
                EditorTextField(
                    controller: nameController,
                  label: _RuleEditorText.ruleName,
                ),
                EditorTextField(
                    controller: versionController,
                  label: _RuleEditorText.ruleVersion,
                ),
                EditorTextField(
                    controller: baseURLController,
                  label: _RuleEditorText.baseUrl,
                ),
              ]
            : [
                EditorSegmentedField<String>(
                  label: isSearch
                      ? _RuleEditorText.searchRuleType
                      : _RuleEditorText.chapterRuleType,
                  value: isSearch ? searchMode : chapterMode,
                  segments: _ruleModeSegments,
                  description: (mode) => mode == RuleMode.api
                      ? '请求接口并从 JSON 响应中提取数据。'
                      : '从网页 HTML 中定位并提取内容。',
                  onChanged: (value) => setState(() {
                    if (isSearch) {
                      searchMode = value;
                    } else {
                      chapterMode = value;
                    }
                  }),
                ),
                EditorAnimatedSection(
                  activeKey: isSearch ? searchMode : chapterMode,
                  child: Column(
                    spacing: 20,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: isSearch
                        ? (searchMode == RuleMode.xpath
                            ? _buildXPathSearchFields()
                            : _buildApiSearchFields())
                        : (chapterMode == RuleMode.xpath
                            ? _buildXPathChapterFields()
                            : _buildApiChapterFields()),
                  ),
                ),
              ],
      ),
    );
  }

  /// Site account: sits above "Login request" in the login section, right next
  /// to the credentials and "Click to log in".
  ///
  /// Accounts are stored in PluginCredentialsStore by rule name, one per site,
  /// never shared across rules.
  Widget _buildAccountFields() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ruleName = nameController.text.trim();
    final hasSavedPair =
        _accountStore.hasToken(ruleName) &&
        (_accountStore.refreshTokenFor(ruleName)?.trim().isNotEmpty ?? false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (manualAuth) ...[
          TextField(
            controller: accessTokenController,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: _accessTokenObscured,
            decoration: ruleInputDecoration(
              context,
              label: _RuleEditorText.authAccessToken,
              hint: hasSavedPair ? '已保存；两个输入框同时留空可保留原值' : null,
              suffix: IconButton(
                tooltip: _accessTokenObscured ? '显示令牌' : '隐藏令牌',
                icon: Icon(
                  _accessTokenObscured
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () => setState(
                  () => _accessTokenObscured = !_accessTokenObscured,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: refreshTokenController,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: _refreshTokenObscured,
            decoration: ruleInputDecoration(
              context,
              label: _RuleEditorText.authRefreshToken,
              hint: hasSavedPair ? '已保存；更新时请同时填写两个令牌' : null,
              suffix: IconButton(
                tooltip: _refreshTokenObscured ? '显示令牌' : '隐藏令牌',
                icon: Icon(
                  _refreshTokenObscured
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                onPressed: () => setState(
                  () => _refreshTokenObscured = !_refreshTokenObscured,
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
        ] else ...[
          TextField(
            controller: accountController,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.next,
            decoration: ruleInputDecoration(context, label: '账号'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: passwordController,
            autocorrect: false,
            enableSuggestions: false,
            obscureText: _passwordObscured,
            decoration: ruleInputDecoration(
              context,
              label: '密码',
              suffix: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: _passwordObscured ? '显示密码' : '隐藏密码',
                    icon: Icon(
                      _passwordObscured
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 20,
                    ),
                    onPressed: () =>
                        setState(() => _passwordObscured = !_passwordObscured),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
        Row(
          children: [
            Expanded(
              child: Text(
                _loginResult ??
                    (manualAuth
                        ? (hasSavedPair
                              ? '本机已保存两个令牌；同时留空保留原值，更新时需成对填写。'
                              : '令牌仅保存在本机，不写入规则；保存令牌不会测试刷新接口。')
                        : '保存账号后点这里，用该规则自己的登录接口实际试一次。'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: _loginResult == null
                      ? colors.onSurfaceVariant
                      : (_loginResult!.contains('已保存') ||
                                _loginResult!.startsWith('登录成功')
                            ? colors.primary
                            : colors.error),
                ),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(minimumSize: const Size(132, 48)),
              onPressed: _loginChecking ? null : _checkLogin,
              icon: _loginChecking
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(manualAuth ? Icons.save_rounded : Icons.login_rounded),
              label: Text(
                _loginChecking
                    ? (manualAuth ? '保存中' : '登录中')
                    : (manualAuth ? '保存令牌' : '点击登录'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAuthSectionCard() {
    return RuleSection(
      title: _RuleEditorText.sectionAuth,
      description: manualAuth
          ? '手动保存两个令牌，并配置刷新请求及响应读取位置'
          : _RuleEditorText.sectionAuthDesc,
      icon: Icons.key_rounded,
      child: Column(
        spacing: 20,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(_RuleEditorText.authEnable),
            subtitle: const Text(_RuleEditorText.authEnableDesc),
            value: authEnabled,
            onChanged: (value) => setState(() {
              authEnabled = value;
              _loginResult = null;
            }),
          ),
          if (authEnabled)
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment<bool>(
                  value: false,
                  label: Text(_RuleEditorText.authModeAccount),
                ),
                ButtonSegment<bool>(
                  value: true,
                  label: Text(_RuleEditorText.authModeManual),
                ),
              ],
              selected: {manualAuth},
              onSelectionChanged: (selection) => setState(() {
                manualAuth = selection.first;
                if (manualAuth &&
                    authRefreshAccessTokenPathController.text.trim().isEmpty) {
                  final tokenPath = authTokenPathController.text.trim();
                  authRefreshAccessTokenPathController.text = tokenPath.isEmpty
                      ? ApiAuthConfig.defaultTokenPath
                      : tokenPath;
                }
                _loginResult = null;
              }),
            ),
          // Accounts collapse together with the login switch: the section folds
          // away when disabled, but the data stays locally.
          EditorAnimatedSection(
            activeKey: authEnabled,
            child: authEnabled
                ? Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      spacing: 20,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildAccountFields(),
                        ..._buildAuthFields(),
                      ],
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      _RuleEditorText.authNotEnabledDesc,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildAuthFields() => [
        if (!manualAuth) ...[
        const EditorSubheader(label: _RuleEditorText.groupLoginRequest),
        EditorSegmentedField<String>(
          label: _RuleEditorText.authLoginMethod,
          value: authLoginMethod,
          segments: _methodSegments,
          onChanged: (value) => setState(() => authLoginMethod = value),
        ),
        EditorTextField(
          controller: authLoginURLController,
          label: _RuleEditorText.authLoginUrl,
        ),
        EditorTextField(
          controller: authLoginHeadersController,
          label: _RuleEditorText.authLoginHeaders,
          minLines: 1,
          maxLines: 10,
        ),
        EditorTextField(
          controller: authLoginQueryController,
          label: _RuleEditorText.authLoginQuery,
          minLines: 1,
          maxLines: 10,
        ),
        EditorSegmentedField<String>(
          label: _RuleEditorText.authLoginBodyType,
          value: authLoginBodyType,
          segments: _authBodyTypeSegments,
          onChanged: (value) => setState(() => authLoginBodyType = value),
        ),
        if (authLoginBodyType != ApiBodyType.none)
          EditorTextField(
            controller: authLoginBodyController,
            label: _RuleEditorText.authLoginBody,
            helper: _RuleEditorText.authLoginBodyHelper,
            minLines: 1,
            maxLines: 10,
          ),
        ],
        EditorSubheader(
          label: manualAuth ? '请求头设置' : _RuleEditorText.groupToken,
        ),
        if (!manualAuth)
          EditorTextField(
            controller: authTokenPathController,
            label: _RuleEditorText.authTokenPath,
            helper: _RuleEditorText.authTokenPathHelper,
          ),
        EditorTextField(
          controller: authTokenHeaderController,
          label: _RuleEditorText.authTokenHeader,
        ),
        EditorTextField(
          controller: authTokenPrefixController,
          label: _RuleEditorText.authTokenPrefix,
          helper: _RuleEditorText.authTokenPrefixHelper,
        ),
        EditorSubheader(
          label: manualAuth ? '令牌刷新（必填）' : '令牌刷新（可选）',
        ),
        EditorSegmentedField<String>(
          label: '刷新请求方法',
          value: authRefreshMethod,
          segments: _methodSegments,
          onChanged: (value) => setState(() => authRefreshMethod = value),
        ),
        EditorTextField(
          controller: authRefreshURLController,
          label: manualAuth
              ? _RuleEditorText.authManualRefreshUrl
              : _RuleEditorText.authRefreshUrl,
          helper: manualAuth
              ? _RuleEditorText.authManualRefreshUrlHelper
              : _RuleEditorText.authRefreshUrlHelper,
        ),
        EditorTextField(
          controller: authRefreshHeadersController,
          label: _RuleEditorText.authRefreshHeaders,
          minLines: 1,
          maxLines: 10,
        ),
        EditorTextField(
          controller: authRefreshQueryController,
          label: _RuleEditorText.authRefreshQuery,
          helper: _RuleEditorText.authRefreshQueryHelper,
          minLines: 1,
          maxLines: 10,
        ),
        EditorSegmentedField<String>(
          label: _RuleEditorText.authRefreshBodyType,
          value: authRefreshBodyType,
          segments: _bodyTypeSegments,
          onChanged: (value) => setState(() => authRefreshBodyType = value),
        ),
        if (authRefreshBodyType != ApiBodyType.none)
          EditorTextField(
            controller: authRefreshBodyController,
            label: _RuleEditorText.authRefreshBody,
            helper: _RuleEditorText.authRefreshBodyHelper,
            minLines: 1,
            maxLines: 10,
          ),
        if (manualAuth) const EditorSubheader(label: '刷新响应读取位置'),
        EditorTextField(
          controller: authRefreshAccessTokenPathController,
          label: manualAuth
              ? _RuleEditorText.authManualAccessPath
              : _RuleEditorText.authRefreshAccessTokenPath,
          helper: manualAuth
              ? r'从刷新响应提取新的访问令牌，如 $.data.token；这是 JSONPath，不是令牌值。'
              : r'留空时沿用令牌路径；刷新响应可填写 $.data.token。',
        ),
        EditorTextField(
          controller: authRefreshTokenPathController,
          label: manualAuth
              ? _RuleEditorText.authManualRefreshPath
              : _RuleEditorText.authRefreshTokenPath,
          helper: manualAuth
              ? _RuleEditorText.authManualRefreshPathHelper
              : _RuleEditorText.authRefreshTokenPathHelper,
        ),
      ];

  ApiAuthConfig? _buildAuthConfig() {
    if (!authEnabled) {
      // Turning the switch off only disables it; the template is kept intact so
      // it can be reused when re-enabled.
      return widget.plugin.auth?.copyWith(enabled: false);
    }
    final url = manualAuth ? '' : authLoginURLController.text.trim();
    if (!manualAuth && widget.plugin.auth?.usesSavedToken == true && url.isEmpty) {
      return widget.plugin.auth!.copyWith(enabled: true);
    }
    if (!manualAuth && url.isEmpty) {
      throw const FormatException('登录接口地址不能为空');
    }
    final refreshUrl = authRefreshURLController.text.trim();
    if (manualAuth && refreshUrl.isEmpty) {
      throw const FormatException('手动填写令牌需要配置刷新接口');
    }
    if (manualAuth &&
        authRefreshAccessTokenPathController.text.trim().isEmpty) {
      throw const FormatException('请填写新访问令牌路径');
    }
    final refresh = refreshUrl.isEmpty
        ? null
        : ApiRequestConfig(
            method: authRefreshMethod,
            url: refreshUrl,
            headers: _parseJsonMap(authRefreshHeadersController, '刷新请求头'),
            query: _parseJsonMap(authRefreshQueryController, '刷新查询参数'),
            bodyType: authRefreshBodyType,
            body: _parseBody(
              authRefreshBodyController,
              authRefreshBodyType,
              '刷新请求体',
            ),
          );
    return ApiAuthConfig(
      enabled: true,
      login: manualAuth
          ? ApiRequestConfig()
          : ApiRequestConfig(
              method: authLoginMethod,
              url: url,
              headers: _parseJsonMap(authLoginHeadersController, '登录请求头'),
              query: _parseJsonMap(authLoginQueryController, '登录查询参数'),
              bodyType: authLoginBodyType,
              body: _parseBody(
                authLoginBodyController,
                authLoginBodyType,
                '登录请求体',
              ),
            ),
      refresh: refresh,
      tokenPath: authTokenPathController.text.trim().isEmpty
          ? ApiAuthConfig.defaultTokenPath
          : authTokenPathController.text.trim(),
      refreshAccessTokenPath:
          authRefreshAccessTokenPathController.text.trim(),
      refreshTokenPath: authRefreshTokenPathController.text.trim(),
      headerName: authTokenHeaderController.text.trim().isEmpty
          ? ApiAuthConfig.defaultHeaderName
          : authTokenHeaderController.text.trim(),
      tokenPrefix: authTokenPrefixController.text,
    );
  }

  Widget _buildAdvancedOptionsCard() {
    return RuleSection(
      title: _RuleEditorText.advancedOptions,
      icon: Icons.tune_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const EditorSubheader(label: _RuleEditorText.groupBehavior),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(_RuleEditorText.legacyParser),
            subtitle: const Text(_RuleEditorText.legacyParserDesc),
            value: useLegacyParser,
            onChanged: (value) => setState(() => useLegacyParser = value),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(_RuleEditorText.adBlocker),
            subtitle: const Text(_RuleEditorText.adBlockerDesc),
            value: adBlocker,
            onChanged: (value) => setState(() => adBlocker = value),
          ),
          const EditorSubheader(label: _RuleEditorText.groupNetwork),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(_RuleEditorText.directConnection),
            subtitle: const Text(_RuleEditorText.directConnectionDesc),
            value: directConnection,
            onChanged: (value) => setState(() {
              directConnection = value;
              directConnectionUserOverridden = true;
            }),
          ),
          const SizedBox(height: 8),
          EditorTextField(
            controller: userAgentController,
            label: _RuleEditorText.userAgent,
            helper: _RuleEditorText.userAgentHelper,
          ),
          const SizedBox(height: 16),
          EditorTextField(
            controller: refererController,
            label: _RuleEditorText.referer,
            helper: _RuleEditorText.refererHelper,
          ),
          if (searchMode == RuleMode.xpath) ...[
            const EditorSubheader(label: _RuleEditorText.groupAntiCrawler),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(_RuleEditorText.antiCrawlerEnable),
              subtitle: const Text(_RuleEditorText.antiCrawlerEnableDesc),
              value: antiCrawlerEnabled,
              onChanged: (value) => setState(() => antiCrawlerEnabled = value),
            ),
            EditorAnimatedSection(
              activeKey: antiCrawlerEnabled,
              child: antiCrawlerEnabled
                  ? Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Column(
                        spacing: 16,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: _buildAntiCrawlerFields(),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildAntiCrawlerFields() => [
        EditorSegmentedField<int>(
          label: _RuleEditorText.captchaTypeLabel,
          value: captchaType,
          segments: const [
            ButtonSegment(
              value: CaptchaType.imageCaptcha,
              label: Text(_RuleEditorText.captchaTypeImage),
            ),
            ButtonSegment(
              value: CaptchaType.autoClickButton,
              label: Text(_RuleEditorText.captchaTypeAutoClick),
            ),
            ButtonSegment(
              value: CaptchaType.customJavaScript,
              label: Text(_RuleEditorText.captchaTypeScript),
            ),
          ],
          onChanged: (value) => setState(() => captchaType = value),
          description: (value) => switch (value) {
            CaptchaType.imageCaptcha => _RuleEditorText.captchaTypeImageDesc,
        CaptchaType.autoClickButton => _RuleEditorText.captchaTypeAutoClickDesc,
        CaptchaType.customJavaScript => _RuleEditorText.captchaTypeScriptDesc,
            _ => _RuleEditorText.captchaTypeUnknownDesc,
          },
        ),
        EditorSegmentedField<int>(
          label: _RuleEditorText.captchaDetectTypeLabel,
          value: captchaDetectType,
          segments: const [
            ButtonSegment(
              value: CaptchaDetectType.xpath,
              label: Text(_RuleEditorText.modeXPath),
            ),
            ButtonSegment(
              value: CaptchaDetectType.text,
              label: Text(_RuleEditorText.captchaDetectText),
            ),
            ButtonSegment(
              value: CaptchaDetectType.regex,
              label: Text(_RuleEditorText.captchaDetectRegex),
            ),
          ],
          onChanged: (value) => setState(() => captchaDetectType = value),
          description: (_) => _RuleEditorText.captchaDetectTypeDesc,
        ),
        EditorTextField(
          controller: captchaDetectValueController,
          label: _RuleEditorText.captchaDetectValue,
          hint: captchaDetectType == CaptchaDetectType.text
              ? _RuleEditorText.captchaDetectValueHintText
              : captchaDetectType == CaptchaDetectType.regex
                  ? _RuleEditorText.captchaDetectValueHintRegex
                  : _RuleEditorText.captchaDetectValueHintXPath,
          helper: _RuleEditorText.captchaDetectValueHelper,
        ),
        EditorAnimatedSection(
          activeKey: captchaType,
          child: Column(
            spacing: 16,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (captchaType == CaptchaType.imageCaptcha) ...[
                EditorTextField(
                  controller: captchaImageController,
                  label: _RuleEditorText.captchaImage,
                  hint: _RuleEditorText.captchaImageHint,
                ),
                EditorTextField(
                  controller: captchaInputController,
                  label: _RuleEditorText.captchaInput,
                  hint: _RuleEditorText.captchaInputHint,
                ),
              ],
              if (captchaType != CaptchaType.customJavaScript)
                EditorTextField(
                  controller: captchaButtonController,
                  label: captchaType == CaptchaType.imageCaptcha
                      ? _RuleEditorText.captchaSubmitButton
                      : _RuleEditorText.verifyButton,
                  hint: _RuleEditorText.captchaButtonHint,
                ),
              if (captchaType == CaptchaType.customJavaScript)
                EditorTextField(
                  controller: captchaScriptController,
                  label: _RuleEditorText.captchaScript,
                  hint: _RuleEditorText.captchaScriptHint,
                  helper: _RuleEditorText.captchaScriptHelper,
                  maxLines: 8,
                ),
            ],
          ),
        ),
      ];

  List<Widget> _buildXPathSearchFields() => [
        EditorSegmentedField<String>(
          label: _RuleEditorText.searchMethod,
          value: usePost ? 'POST' : 'GET',
          segments: _methodSegments,
          onChanged: (value) => setState(() => usePost = value == 'POST'),
        ),
        EditorTextField(
          controller: searchURLController,
          label: _RuleEditorText.searchUrl,
        ),
        EditorTextField(
          controller: searchListController,
          label: _RuleEditorText.searchListXPath,
        ),
        EditorTextField(
          controller: searchNameController,
          label: _RuleEditorText.itemNameXPath,
        ),
        EditorTextField(
          controller: searchResultController,
          label: _RuleEditorText.itemLinkXPath,
        ),
      ];

  List<Widget> _buildXPathChapterFields() => [
        EditorTextField(
          controller: chapterRoadsController,
          label: _RuleEditorText.roadListXPath,
          helper: _RuleEditorText.roadListXPathHelper,
        ),
        EditorTextField(
          controller: chapterResultController,
          label: _RuleEditorText.episodeListXPath,
          helper: _RuleEditorText.episodeListXPathHelper,
        ),
        EditorTextField(
          controller: chapterRoadNameController,
          label: _RuleEditorText.roadNameXPath,
          helper: _RuleEditorText.roadNameXPathHelper,
        ),
      ];

  List<Widget> _buildApiSearchFields() => [
        EditorSegmentedField<String>(
          label: _RuleEditorText.searchMethod,
          value: searchApiMethod,
          segments: _methodSegments,
          onChanged: (value) => setState(() => searchApiMethod = value),
        ),
        EditorTextField(
          controller: searchApiURLController,
          label: _RuleEditorText.searchRequestUrl,
        ),
        EditorTextField(
          controller: searchApiHeadersController,
          label: _RuleEditorText.searchHeaders,
          minLines: 1,
          maxLines: 10,
        ),
        EditorTextField(
          controller: searchApiQueryController,
          label: _RuleEditorText.searchQuery,
          minLines: 1,
          maxLines: 10,
        ),
        EditorSegmentedField<String>(
          label: _RuleEditorText.searchBodyType,
          value: searchApiBodyType,
          segments: _requestBodyTypeSegments,
          onChanged: (value) => setState(() => searchApiBodyType = value),
        ),
        if (searchApiBodyType != ApiBodyType.none)
          EditorTextField(
            controller: searchApiBodyController,
            label: _RuleEditorText.searchBody,
            minLines: 1,
            maxLines: 10,
          ),
        EditorTextField(
          controller: searchApiListPathController,
          label: _RuleEditorText.searchListPath,
        ),
        EditorTextField(
          controller: searchApiNamePathController,
          label: _RuleEditorText.itemNamePath,
        ),
        EditorTextField(
          controller: searchApiSourcePathController,
          label: _RuleEditorText.itemSourcePath,
        ),
        EditorTextField(
          controller: searchApiSourceTemplateController,
          label: _RuleEditorText.detailPageUrl,
          helper: _RuleEditorText.detailPageUrlHelper,
        ),
      ];

  List<Widget> _buildApiChapterFields() => [
        EditorSegmentedField<String>(
          label: _RuleEditorText.chapterMethod,
          value: chapterApiMethod,
          segments: _methodSegments,
          onChanged: (value) => setState(() => chapterApiMethod = value),
        ),
        EditorTextField(
          controller: chapterApiURLController,
          label: _RuleEditorText.chapterRequestUrl,
        ),
        EditorTextField(
          controller: chapterApiHeadersController,
          label: _RuleEditorText.chapterHeaders,
          minLines: 1,
          maxLines: 10,
        ),
        EditorTextField(
          controller: chapterApiQueryController,
          label: _RuleEditorText.chapterQuery,
          minLines: 1,
          maxLines: 10,
        ),
        EditorSegmentedField<String>(
          label: _RuleEditorText.chapterBodyType,
          value: chapterApiBodyType,
          segments: _requestBodyTypeSegments,
          onChanged: (value) => setState(() => chapterApiBodyType = value),
        ),
        if (chapterApiBodyType != ApiBodyType.none)
          EditorTextField(
            controller: chapterApiBodyController,
            label: _RuleEditorText.chapterBody,
            minLines: 1,
            maxLines: 10,
          ),
        EditorSegmentedField<String>(
          label: _RuleEditorText.chapterResponseFormat,
          value: chapterApiFormat,
          segments: const [
            ButtonSegment(
              value: ApiChapterFormat.nested,
              label: Text(_RuleEditorText.formatNested),
            ),
            ButtonSegment(
              value: ApiChapterFormat.delimited,
              label: Text(_RuleEditorText.formatDelimited),
            ),
          ],
          onChanged: (value) => setState(() => chapterApiFormat = value),
        ),
        EditorAnimatedSection(
          activeKey: chapterApiFormat,
          child: Column(
            spacing: 16,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: chapterApiFormat == ApiChapterFormat.nested
                ? [
                    EditorTextField(
                      controller: chapterApiRoadsPathController,
                      label: _RuleEditorText.roadListPath,
                    ),
                    EditorTextField(
                      controller: chapterApiRoadNamePathController,
                      label: _RuleEditorText.roadNamePath,
                    ),
                    EditorTextField(
                      controller: chapterApiEpisodesPathController,
                      label: _RuleEditorText.episodeListPath,
                      helper: _RuleEditorText.episodeListPathHelper,
                    ),
                    EditorTextField(
                      controller: chapterApiEpisodeNamePathController,
                      label: _RuleEditorText.episodeNamePath,
                    ),
                    EditorTextField(
                      controller: chapterApiEpisodeURLPathController,
                      label: _RuleEditorText.playbackEntryPath,
                      helper: _RuleEditorText.playbackEntryPathHelper,
                    ),
                  ]
                : [
                    EditorTextField(
                      controller: chapterApiRoadNamesPathController,
                      label: _RuleEditorText.roadNamesPath,
                    ),
                    EditorTextField(
                      controller: chapterApiRoadEpisodesPathController,
                      label: _RuleEditorText.roadEpisodesPath,
                      helper: _RuleEditorText.roadEpisodesPathHelper,
                    ),
                    EditorTextField(
                      controller: chapterApiRoadSeparatorController,
                      label: _RuleEditorText.roadSeparator,
                    ),
                    EditorTextField(
                      controller: chapterApiEpisodeSeparatorController,
                      label: _RuleEditorText.episodeSeparator,
                    ),
                    EditorTextField(
                      controller: chapterApiFieldSeparatorController,
                      label: _RuleEditorText.fieldSeparator,
                    ),
                  ],
          ),
        ),
        EditorTextField(
          controller: chapterApiVariablesController,
          label: _RuleEditorText.responseVariables,
          minLines: 1,
          maxLines: 10,
        ),
        EditorTextField(
          controller: chapterApiPageURLController,
          label: _RuleEditorText.playPageUrl,
          helper: _RuleEditorText.playPageUrlHelper,
        ),
        EditorTextField(
          controller: chapterApiPageQueryController,
          label: _RuleEditorText.playPageQuery,
          helper: _RuleEditorText.playPageQueryHelper,
          minLines: 1,
          maxLines: 10,
        ),
        ..._buildPlayApiFields(),
      ];

  List<Widget> _buildPlayApiFields() => [
        const EditorSubheader(label: _RuleEditorText.groupPlayApi),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text(_RuleEditorText.playApiEnable),
          subtitle: const Text(_RuleEditorText.playApiEnableDesc),
          value: _playApiEnabled,
          onChanged: (value) => setState(() => _playApiEnabled = value),
        ),
        EditorAnimatedSection(
          activeKey: _playApiEnabled,
          child: _playApiEnabled
              ? Column(
                  spacing: 20,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    EditorSegmentedField<String>(
                      label: _RuleEditorText.chapterMethod,
                      value: playApiMethod,
                      segments: _methodSegments,
                  onChanged: (value) => setState(() => playApiMethod = value),
                    ),
                    EditorTextField(
                      controller: playApiURLController,
                      label: _RuleEditorText.playApiUrl,
                      helper: _RuleEditorText.playApiUrlHelper,
                    ),
                    EditorTextField(
                      controller: playApiHeadersController,
                      label: _RuleEditorText.playApiHeaders,
                      minLines: 1,
                      maxLines: 10,
                    ),
                    EditorTextField(
                      controller: playApiQueryController,
                      label: _RuleEditorText.playApiQuery,
                      minLines: 1,
                      maxLines: 10,
                    ),
                    EditorSegmentedField<String>(
                      label: _RuleEditorText.playApiBodyType,
                      value: playApiBodyType,
                      segments: _requestBodyTypeSegments,
                  onChanged: (value) => setState(() => playApiBodyType = value),
                    ),
                    if (playApiBodyType != ApiBodyType.none)
                      EditorTextField(
                        controller: playApiBodyController,
                        label: _RuleEditorText.playApiBody,
                        helper: _RuleEditorText.playApiBodyHelper,
                        minLines: 1,
                        maxLines: 10,
                      ),
                    EditorTextField(
                      controller: chapterApiPlayVariablesController,
                      label: _RuleEditorText.playVariables,
                      helper: _RuleEditorText.playVariablesHelper,
                      minLines: 1,
                      maxLines: 10,
                    ),
                    EditorTextField(
                      controller: playApiUrlPathController,
                      label: _RuleEditorText.playApiUrlPath,
                      helper: _RuleEditorText.playApiUrlPathHelper,
                    ),
                  ],
                )
              : Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    _RuleEditorText.playApiNotEnabledDesc,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
        ),
      ];

  Plugin? _tryBuildEditedPlugin() {
    try {
      return _buildEditedPlugin();
    } catch (error) {
      _showEditorError(error);
      return null;
    }
  }

  Plugin _buildEditedPlugin() {
    final searchConfig = _buildSearchApiConfig();
    final chapterConfig = _buildChapterApiConfig();
    final authConfig = _buildAuthConfig();
    return Plugin(
      grpc: widget.plugin.grpc,
      protobufHttp: widget.plugin.protobufHttp,
      api: searchMode == RuleMode.api || chapterMode == RuleMode.api
          ? ApiEndpoints.apiLevel.toString()
          : _api,
      type: _type,
      name: nameController.text,
      version: versionController.text,
      muliSources: _muliSources,
      useWebview: _useWebview,
      useNativePlayer: _useNativePlayer,
      usePost: usePost,
      useLegacyParser: useLegacyParser,
      adBlocker: adBlocker,
      directConnection: directConnection,
      directConnectionUserOverridden: directConnectionUserOverridden,
      userAgent: userAgentController.text,
      baseUrl: baseURLController.text,
      searchURL: searchURLController.text,
      searchList: searchListController.text,
      searchName: searchNameController.text,
      searchResult: searchResultController.text,
      chapterRoads: chapterRoadsController.text,
      chapterResult: chapterResultController.text,
      chapterRoadName: chapterRoadNameController.text.trim(),
      referer: refererController.text,
      searchMode: searchMode,
      chapterMode: chapterMode,
      searchApiConfig: searchConfig,
      chapterApiConfig: chapterConfig,
      antiCrawlerConfig: AntiCrawlerConfig(
        enabled: antiCrawlerEnabled,
        captchaType: captchaType,
        captchaImage: captchaImageController.text,
        captchaInput: captchaInputController.text,
        captchaButton: captchaButtonController.text,
        captchaDetectType: captchaDetectType,
        captchaDetectValue: captchaDetectValueController.text,
        captchaScript: captchaScriptController.text,
      ),
      // Built by the login tab; null when login is disabled. Here null means
      // "the user turned it off", not "silently dropped".
      auth: authConfig,
    );
  }

  ApiSearchConfig _buildSearchApiConfig() {
    final shouldValidate = searchMode == RuleMode.api;
    String valueOf(TextEditingController controller) =>
        shouldValidate ? controller.text.trim() : controller.text;
    final config = ApiSearchConfig(
      request: ApiRequestConfig(
        method: searchApiMethod,
        url: valueOf(searchApiURLController),
        headers: _parseJsonMap(searchApiHeadersController, '搜索请求头'),
        query: _parseJsonMap(searchApiQueryController, '搜索查询参数'),
        bodyType: searchApiBodyType,
        protoMethod: widget.plugin.searchApiConfig.request.protoMethod,
        module: widget.plugin.searchApiConfig.request.module,
        action: widget.plugin.searchApiConfig.request.action,
        body: _parseBody(searchApiBodyController, searchApiBodyType, '搜索请求体'),
      ),
      listPath: valueOf(searchApiListPathController),
      namePath: valueOf(searchApiNamePathController),
      sourcePath: valueOf(searchApiSourcePathController),
      sourceTemplate: valueOf(searchApiSourceTemplateController),
    );
    if (!shouldValidate) return config;
    if (config.request.url.isEmpty) {
      throw const FormatException('搜索请求地址不能为空');
    }
    if (_isNativeRequest(config.request.bodyType)) return config;
    const ApiRuleStrategy()
      ..prepareRequest(config.request, const {'keyword': 'test'})
      ..validateSearchConfig(config);
    return config;
  }

  ApiChapterConfig _buildChapterApiConfig() {
    final pageUrl = chapterApiPageURLController.text.trim();
    final variablesRaw = _parseJsonMap(chapterApiVariablesController, '选集响应变量');
    final config = ApiChapterConfig(
      request: ApiRequestConfig(
        method: chapterApiMethod,
        url: chapterApiURLController.text.trim(),
        headers: _parseJsonMap(chapterApiHeadersController, '选集请求头'),
        query: _parseJsonMap(chapterApiQueryController, '选集查询参数'),
        bodyType: chapterApiBodyType,
        protoMethod: widget.plugin.chapterApiConfig.request.protoMethod,
        module: widget.plugin.chapterApiConfig.request.module,
        action: widget.plugin.chapterApiConfig.request.action,
        body: _parseBody(chapterApiBodyController, chapterApiBodyType, '选集请求体'),
      ),
      format: chapterApiFormat,
      roadsPath: chapterApiRoadsPathController.text.trim(),
      roadNamePath: chapterApiRoadNamePathController.text.trim(),
      episodesPath: chapterApiEpisodesPathController.text.trim(),
      episodeNamePath: chapterApiEpisodeNamePathController.text.trim(),
      episodeUrlPath: chapterApiEpisodeURLPathController.text.trim(),
      roadNamesPath: chapterApiRoadNamesPathController.text.trim(),
      roadEpisodesPath: chapterApiRoadEpisodesPathController.text.trim(),
      roadSeparator: chapterApiRoadSeparatorController.text,
      episodeSeparator: chapterApiEpisodeSeparatorController.text,
      fieldSeparator: chapterApiFieldSeparatorController.text,
      variables: variablesRaw.map(
        (key, value) => MapEntry(key, value.toString()),
      ),
      episodePage: pageUrl.isEmpty
          ? null
          : ApiEpisodePageConfig(
              url: pageUrl,
              query: _parseJsonMap(chapterApiPageQueryController, '播放页查询参数'),
            ),
      // Turning the switch off drops the block entirely; there is no separate
      // enabled flag in the rule format, so an absent block means "webview".
      play: _playApiEnabled ? _buildPlayApiConfig() : null,
    );
    if (chapterMode != RuleMode.api) return config;
    if (config.request.url.isEmpty) {
      throw const FormatException('选集请求地址不能为空');
    }
    const strategy = ApiRuleStrategy();
    strategy.validateChapterConfig(config);
    if (_isNativeRequest(config.request.bodyType)) return config;
    strategy.prepareRequest(config.request, const {'source': 'test'});
    return config;
  }

  ApiPlayConfig _buildPlayApiConfig() {
    final urlPath = playApiUrlPathController.text.trim();
    if (urlPath.isEmpty) {
      throw const FormatException('媒体地址路径不能为空');
    }
    final config = ApiPlayConfig(
      request: ApiRequestConfig(
        method: playApiMethod,
        url: playApiURLController.text.trim(),
        headers: _parseJsonMap(playApiHeadersController, '播放请求头'),
        query: _parseJsonMap(playApiQueryController, '播放查询参数'),
        bodyType: playApiBodyType,
        protoMethod:
            widget.plugin.chapterApiConfig.play?.request.protoMethod ?? '',
        module: widget.plugin.chapterApiConfig.play?.request.module,
        action: widget.plugin.chapterApiConfig.play?.request.action,
        body: _parseBody(playApiBodyController, playApiBodyType, '播放请求体'),
      ),
      urlPath: urlPath,
      variables: _parseJsonMap(
        chapterApiPlayVariablesController,
        '播放请求变量',
      ).map((key, value) => MapEntry(key, value.toString())),
    );
    if (_isNativeRequest(config.request.bodyType)) return config;
    const ApiRuleStrategy()
      ..preparePlayRequest(
        config,
        'https://example.com/episode',
        playVariables: {for (final name in config.variables.keys) name: 1},
      )
      ..validatePlayConfig(config);
    return config;
  }

  Map<String, dynamic> _parseJsonMap(
    TextEditingController controller,
    String label,
  ) {
    final text = controller.text.trim();
    if (text.isEmpty) return <String, dynamic>{};
    final value = jsonDecode(text);
    if (value is! Map) throw FormatException('$label 必须是 JSON 对象');
    return value.map((key, value) => MapEntry(key.toString(), value));
  }

  dynamic _parseBody(
    TextEditingController controller,
    String bodyType,
    String label,
  ) {
    if (bodyType == ApiBodyType.none) return null;
    final text = controller.text.trim();
    if (text.isEmpty) return <String, dynamic>{};
    final dynamic value;
    try {
      value = jsonDecode(text);
    } on FormatException catch (error) {
      throw FormatException('$label 不是有效 JSON：${error.message}');
    }
    if (bodyType == ApiBodyType.form && value is! Map) {
      throw FormatException('$label 在表单模式下必须是 JSON 对象');
    }
    return value;
  }

  void _showEditorError(Object error) {
    if (!mounted) return;
    setState(() => _editorError = error.toString());
    if (_formScroll.hasClients) {
      _formScroll.animateTo(
        0,
          duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
      );
    }
  }
}
