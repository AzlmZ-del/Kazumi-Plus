import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/bean/settings/settings_large_app_bar.dart';
import 'package:kazumi/bean/widget/empty_state_widget.dart';
import 'package:kazumi/bean/widget/error_widget.dart';
import 'package:kazumi/bean/widget/expressive_motion.dart';
import 'package:kazumi/bean/widget/loading_indicator.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/bean/widget/two_pane_layout.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/roads/road_module.dart';
import 'package:kazumi/modules/search/plugin_search_module.dart';
import 'package:kazumi/pages/plugin_editor/plugin_test_error.dart';
import 'package:kazumi/pages/plugin_editor/rule_management_widgets.dart';
import 'package:kazumi/pages/video/video_playback_args.dart';
import 'package:kazumi/pages/webview/internal_browser_page.dart';
import 'package:kazumi/plugins/api_rule_config.dart';
import 'package:kazumi/plugins/plugins.dart';
import 'package:kazumi/request/apis/bangumi_api.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/utils/keyboard.dart';
import 'package:kazumi/utils/speed_tier.dart';
import 'package:url_launcher/url_launcher.dart';

enum _TestStage { response, results, roads }

enum _StageStatus { idle, running, done, failed }

/// Link text in result cards is always green, not the theme color (specified by the user on 2026-10-22).
///
/// Reuses the fast-tier speed color so the two hardcoded values cannot drift apart.
const _linkGreen = kSpeedTierFastColor;

/// Request latency tiers: < 500ms green, 500-1000ms orange, >= 1000ms red;
/// falls back to the default color when no latency is recorded.
Color _elapsedColor(int? ms, Color fallback) =>
    speedTierColor(speedTierOf(ms), fallback);

class PluginTestPage extends StatefulWidget {
  const PluginTestPage({
    super.key,
    required this.plugin,
  });

  final Plugin plugin;

  @override
  State<PluginTestPage> createState() => _PluginTestPageState();
}

class _PluginTestPageState extends State<PluginTestPage>
    with KazumiDialogOwner {
  late final Plugin plugin;
  final testKeywordController = TextEditingController();

  String searchRaw = "";
  String chapterRaw = "";
  PluginSearchResponse? searchRes;
  List<Road>? chapters;
  bool isTesting = false;
  bool _hasRun = false;
  int _runId = 0;
  int? _searchElapsedMs;
  int? _chapterElapsedMs;
  String errorMsg = "";
  List<String> searchDiagnostics = [];
  List<String> chapterDiagnostics = [];
  final Map<int, String> _itemFragmentMap = {};
  int? _shownFragmentIndex;

  /// Index of the search result whose playback roads are being viewed (0-based).
  int _selectedItemIndex = 0;

  /// Chapter request sequence number; responses superseded by a later tap are discarded.
  int _chapterRunId = 0;

  /// Whether a chapter request is in flight (used while tapping another result).
  bool _chapterLoading = false;

  /// Defaults to the furthest stage reached.
  _TestStage? _pickedStage;
  int _roadIndex = 0;

  bool get _hasSearchRaw => searchRaw.isNotEmpty;

  bool get _hasSearchData => searchRes?.data.isNotEmpty ?? false;

  bool get _hasChapters => chapters?.isNotEmpty ?? false;

  bool get _needChapterParse =>
      plugin.chapterMode == RuleMode.api || plugin.chapterRoads.isNotEmpty;

  CancelToken? _testCancelToken;

  @override
  void initState() {
    super.initState();
    plugin = widget.plugin;
    testKeywordController.addListener(
        () => errorMsg.isNotEmpty ? setState(() => errorMsg = "") : null);
  }

  @override
  void dispose() {
    _testCancelToken?.cancel();
    testKeywordController.dispose();
    super.dispose();
  }

  void _resetState() => setState(() {
        _runId++;
        isTesting = false;
        _hasRun = false;
        _testCancelToken?.cancel();
        _testCancelToken = null;
        searchRaw = "";
        chapterRaw = "";
        searchRes = null;
        chapters = null;
        errorMsg = "";
        _searchElapsedMs = null;
        _chapterElapsedMs = null;
        searchDiagnostics = [];
        chapterDiagnostics = [];
        _itemFragmentMap.clear();
        _shownFragmentIndex = null;
        _selectedItemIndex = 0;
        _chapterRunId++;
        _chapterLoading = false;
        _pickedStage = null;
        _roadIndex = 0;
      });

  void _toggleFragment(int index) => setState(
      () => _shownFragmentIndex = _shownFragmentIndex == index ? null : index);

  Future<void> _startTest() async {
    if (isTesting) return;
    final keyword = testKeywordController.text.trim();
    if (keyword.isEmpty) {
      setState(() => errorMsg = '请输入番剧名称');
      return;
    }
    _resetState();
    // Ignore late responses when cancellation is not honored.
    final runId = _runId;
    final cancelToken = _testCancelToken = CancelToken();
    setState(() {
      isTesting = true;
      _hasRun = true;
    });
    final stopwatch = Stopwatch()..start();
    try {
      final searchTrace =
          await plugin.traceSearch(keyword, cancelToken: cancelToken);
      if (!mounted || runId != _runId) return;
      setState(() {
        _searchElapsedMs = stopwatch.elapsedMilliseconds;
        searchRaw = searchTrace.rawResponse;
        searchRes = searchTrace.response;
        searchDiagnostics = searchTrace.diagnostics;
        _itemFragmentMap.addAll(searchTrace.matchedFragments.asMap());
      });
      if (_hasSearchData && _needChapterParse) {
        // Defaults to the first one; tapping another result card re-fetches its playback roads.
        await _selectItem(0, cancelToken: cancelToken, throwOnError: true);
      }
    } catch (error, stack) {
      if (!mounted || runId != _runId) return;
      KazumiLogger()
          .e('PluginTest: test failed', error: error, stackTrace: stack);
      final elapsedMs = stopwatch.elapsedMilliseconds;
      final message = await pluginTestErrorMessage(error);
      if (!mounted || runId != _runId) return;
      setState(() {
        _searchElapsedMs ??= elapsedMs;
        errorMsg = message;
      });
    } finally {
      if (mounted && runId == _runId) setState(() => isTesting = false);
    }
  }

  /// Selects search result [index] and fetches its own playback roads.
  ///
  /// With [throwOnError] true the exception is rethrown to the caller (first test run, shown
  /// in the top error card); tapping a card passes false so errors only clear stale data.
  Future<void> _selectItem(
    int index, {
    CancelToken? cancelToken,
    bool throwOnError = false,
  }) async {
    final data = searchRes?.data;
    if (data == null || index < 0 || index >= data.length) return;
    final item = data[index];
    final chapterRunId = ++_chapterRunId;
    setState(() {
      _selectedItemIndex = index;
      _roadIndex = 0;
      chapterRaw = "";
      chapters = null;
      chapterDiagnostics = [];
      _chapterElapsedMs = null;
      _chapterLoading = item.src.isNotEmpty;
    });
    if (item.src.isEmpty) return;
    final stopwatch = Stopwatch()..start();
    try {
      final chapterTrace =
          await plugin.traceChapters(item.src, cancelToken: cancelToken);
      if (!mounted || chapterRunId != _chapterRunId) return;
      setState(() {
        _chapterElapsedMs = stopwatch.elapsedMilliseconds;
        chapterRaw = chapterTrace.rawResponse;
        chapters = chapterTrace.roads;
        chapterDiagnostics = chapterTrace.diagnostics;
        _chapterLoading = false;
      });
    } catch (error, stack) {
      if (!mounted || chapterRunId != _chapterRunId) return;
      setState(() {
        _chapterElapsedMs = stopwatch.elapsedMilliseconds;
        _chapterLoading = false;
      });
      if (throwOnError) rethrow;
      KazumiLogger().e('PluginTest: chapter fetch failed',
          error: error, stackTrace: stack);
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '获取播放线路失败');
      }
    }
  }

  /// Tapping a result card: selects that result and re-fetches its playback roads.
  Future<void> _onItemTap(int index) async {
    if (isTesting) return;
    // Already selected and data still present: skip the duplicate request.
    if (index == _selectedItemIndex && chapters != null) return;
    await _selectItem(index);
  }

  _StageStatus _statusOf(_TestStage stage) {
    final (done, reached) = switch (stage) {
      _TestStage.response => (_hasSearchRaw, true),
      _TestStage.results => (_hasSearchData, _hasSearchRaw),
      _TestStage.roads => (_hasChapters, _hasSearchData && _needChapterParse),
    };
    if (done) return _StageStatus.done;
    if (!_hasRun || !reached) return _StageStatus.idle;
    return isTesting || _chapterLoading
        ? _StageStatus.running
        : _StageStatus.failed;
  }

  _TestStage get _stage =>
      _pickedStage ??
      _TestStage.values.lastWhere(
        (stage) => _statusOf(stage) != _StageStatus.idle,
        orElse: () => _TestStage.response,
      );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final twoPane = TwoPaneLayout.fits(constraints);
          final controls = [
            SettingsLargeAppBar(
              title: '测试规则',
              subtitle: [
                if (plugin.name.isNotEmpty) plugin.name,
                if (plugin.baseUrl.isNotEmpty) ruleHostOf(plugin.baseUrl),
              ].join(' · '),
              actions: [
                IconButton(
                  onPressed: _resetState,
                  icon: const Icon(Icons.restart_alt_rounded),
                  tooltip: '重置测试',
                ),
              ],
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 24,
                  children: [
                    _buildKeywordField(),
                    if (twoPane || _hasRun) _buildStages(vertical: twoPane),
                  ],
                ),
              ),
            ),
          ];
          if (!twoPane) {
            return Scaffold(
              body: CustomScrollView(slivers: [
                ...controls,
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
                  sliver: _buildDetail(),
                ),
              ]),
            );
          }
          return TwoPaneLayout(
            leading: CustomScrollView(slivers: controls),
            detail: CustomScrollView(
              key: ValueKey(_stage),
              slivers: [
                SliverLayoutBuilder(
                  builder: (context, pane) => SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal:
                          math.max(16, (pane.crossAxisExtent - 760) / 2),
                    ).copyWith(top: 16, bottom: 32),
                    sliver: _buildDetail(),
                  ),
                ),
              ],
            ),
          );
        },
      );

  Widget _buildKeywordField() {
    final colors = Theme.of(context).colorScheme;
    return SearchBar(
      controller: testKeywordController,
      readOnly: isTesting,
      hintText: '番剧名称',
      elevation: const WidgetStatePropertyAll(0),
      constraints: const BoxConstraints(minHeight: 64),
      padding: const WidgetStatePropertyAll(
          EdgeInsetsDirectional.only(start: 20, end: 8)),
      textInputAction: TextInputAction.search,
      onTap: reopenKeyboard,
      onSubmitted: (_) => _startTest(),
      leading: const Icon(Icons.search_rounded),
      // The search bar tints icons without a color.
      trailing: [
        isTesting
            ? IconButton.filledTonal(
                tooltip: '停止测试',
                style: IconButton.styleFrom(fixedSize: const Size(64, 48)),
                onPressed: _resetState,
                icon: Icon(Icons.stop_rounded,
                    color: colors.onSecondaryContainer),
              )
            : IconButton.filled(
                tooltip: '开始测试',
                style: IconButton.styleFrom(fixedSize: const Size(64, 48)),
                onPressed: _startTest,
                icon: Icon(Icons.play_arrow_rounded, color: colors.onPrimary),
              ),
      ],
    );
  }

  Widget _buildStages({required bool vertical}) {
    final episodes =
        chapters?.fold(0, (count, road) => count + road.data.length) ?? 0;
    final tiles = [
      for (final (stage, icon, value, label, elapsedMs) in [
        (
          _TestStage.response,
          Icons.language_rounded,
          _hasSearchRaw ? _compactCount(searchRaw.length) : null,
          '响应字符',
          _searchElapsedMs
        ),
        (
          _TestStage.results,
          Icons.format_list_bulleted_rounded,
          _hasSearchRaw ? '${searchRes?.data.length ?? 0}' : null,
          '搜索结果',
          null
        ),
        (
          _TestStage.roads,
          Icons.video_library_rounded,
          chapters == null ? null : '${chapters!.length}',
          episodes > 0
              ? '线路 · $episodes 集'
              : _needChapterParse
                  ? '播放线路'
                  : '无需解析线路',
          _chapterElapsedMs
        ),
      ])
        _StageTile(
          icon: icon,
          value: value,
          label: label,
          elapsedMs: elapsedMs,
          status: _statusOf(stage),
          selected: _hasRun && _stage == stage,
          vertical: vertical,
          first: stage == _TestStage.values.first,
          last: stage == _TestStage.values.last,
          onTap: _hasRun ? () => setState(() => _pickedStage = stage) : null,
        ),
    ];
    if (vertical) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: splitListRowGap,
        children: tiles,
      );
    }
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: splitListRowGap,
        children: [for (final tile in tiles) Expanded(child: tile)],
      ),
    );
  }

  static String _compactCount(int count) => count < 1000
      ? '$count'
      : '${(count / 1000).toStringAsFixed(count < 10000 ? 1 : 0)}K';

  Widget _buildDetail() {
    if (errorMsg.isNotEmpty && !isTesting) return _fill(_buildError());
    if (!_hasRun) {
      return _fill(const GeneralEmptyState(
        icon: Icons.science_rounded,
        title: '输入番剧名称开始测试',
      ));
    }
    return switch (_statusOf(_stage)) {
      _StageStatus.running =>
        _fill(const Center(child: LoadingIndicator(size: 64))),
      _StageStatus.idle => _fill(GeneralEmptyState(
          icon: Icons.hourglass_empty_rounded,
          title: _stage == _TestStage.roads && !_needChapterParse
              ? '未填写选集规则'
              : '等待上一步完成',
        )),
      _StageStatus.failed => SliverList.list(children: [
          GeneralEmptyState(
            icon: Icons.search_off_rounded,
            title: switch (_stage) {
              _TestStage.response => '没有收到响应',
              _TestStage.results => '没有解析到结果',
              _TestStage.roads => '没有解析到线路',
            },
          ),
          _buildDiagnostics(_stage == _TestStage.roads
              ? chapterDiagnostics
              : searchDiagnostics),
        ]),
      _StageStatus.done => switch (_stage) {
          _TestStage.response => _buildResponses(),
          _TestStage.results => _buildResults(),
          _TestStage.roads => _buildRoads(),
        },
    };
  }

  static Widget _fill(Widget child) =>
      SliverFillRemaining(hasScrollBody: false, child: child);

  Widget _buildResponses() => SliverList.list(children: [
        _CodePanel(
          title: '搜索响应',
          code: _formattedRaw(searchRaw),
        ),
        if (chapterRaw.isNotEmpty) ...[
          const SizedBox(height: 8),
          _CodePanel(
            title: '选集响应',
            code: _formattedRaw(chapterRaw),
          ),
        ],
      ]);

  Widget _buildResults() {
    final items = searchRes!.data;
    final theme = Theme.of(context);
    return SliverMainAxisGroup(slivers: [
      SliverToBoxAdapter(child: _buildDiagnostics(searchDiagnostics)),
      SliverList.separated(
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(height: splitListRowGap),
        itemBuilder: (context, index) {
          final item = items[index];
          final isShowingFragment = _shownFragmentIndex == index;
          final isApi = plugin.searchMode == RuleMode.api;
          return SplitListRow(
            first: index == 0,
            last: index == items.length - 1,
            selected: _selectedItemIndex == index,
            onTap: isTesting ? null : () => _onItemTap(index),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildLinkRow(
                  title: '${index + 1}：${item.name}',
                  url: isApi ? 'ID：${item.src}' : item.src,
                  link: !isApi,
                  onUrlTap: !isApi && !isTesting
                      ? () => _copyUrl(item.src)
                      : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildSrcActions(item, theme),
                      IconButton(
                        onPressed: isTesting
                            ? null
                            : () => _toggleFragment(index),
                        isSelected: isShowingFragment,
                        icon: const Icon(Icons.code_rounded),
                        tooltip:
                            isShowingFragment ? '隐藏匹配片段' : '查看匹配片段',
                      ),
                    ],
                  ),
                ),
                if (isShowingFragment)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                    child: _CodePanel(
                      title: '匹配片段',
                      code: _itemFragmentMap[index] ?? '无匹配片段',
                      height: 200,
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    ]);
  }

  Widget _buildRoads() {
    final roads = chapters!;
    final roadIndex = _roadIndex.clamp(0, roads.length - 1);
    final road = roads[roadIndex];
    final colors = Theme.of(context).colorScheme;
    return SliverMainAxisGroup(slivers: [
      SliverToBoxAdapter(child: _buildDiagnostics(chapterDiagnostics)),
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (index, road) in roads.indexed)
              ChoiceChip(
                label: Text('${road.name} · ${road.data.length}'),
                selected: index == roadIndex,
                onSelected: (_) => setState(() => _roadIndex = index),
              ),
          ]),
        ),
      ),
      if (road.identifier.isEmpty)
        const SliverToBoxAdapter(
          child: GeneralEmptyState(
            icon: Icons.video_library_outlined,
            title: '这条线路没有章节',
          ),
        )
      else
        SliverList.separated(
          itemCount: road.identifier.length,
          separatorBuilder: (_, _) => const SizedBox(height: splitListRowGap),
          itemBuilder: (context, index) {
            final url = index < road.data.length ? road.data[index] : '';
            return SplitListRow(
              first: index == 0,
              last: index == road.identifier.length - 1,
              child: _buildLinkRow(
                title: road.identifier[index],
                url: url,
                link: true,
                onUrlTap: url.isEmpty ? null : () => _copyUrl(url),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _episodeActionButton(
                      tooltip: '内部浏览',
                      icon: Icons.travel_explore_rounded,
                      onPressed: url.isEmpty
                          ? null
                          : () => _openEpisodeInternal(road, index),
                      background: colors.secondaryContainer,
                      foreground: colors.onSecondaryContainer,
                    ),
                    const SizedBox(width: 4),
                    _episodeActionButton(
                      tooltip: '外部打开',
                      icon: Icons.open_in_new,
                      onPressed: url.isEmpty
                          ? null
                          : () => _openEpisodeExternal(road, index),
                      background: colors.secondaryContainer,
                      foreground: colors.onSecondaryContainer,
                    ),
                    const SizedBox(width: 4),
                    _episodeActionButton(
                      tooltip: '测试播放',
                      icon: Icons.play_circle_outline,
                      onPressed: url.isEmpty
                          ? null
                          : () => _startTestPlayback(road, index),
                      background: colors.primaryContainer,
                      foreground: colors.onPrimaryContainer,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
    ]);
  }

  Widget _buildLinkRow({
    required String title,
    required String url,
    Widget? trailing,
    bool link = false,
    VoidCallback? onUrlTap,
  }) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final urlStyle = text.bodySmall?.copyWith(
      color: link ? _linkGreen : colors.onSurfaceVariant,
    );
    return Padding(
      padding:
          EdgeInsetsDirectional.fromSTEB(16, 12, trailing == null ? 16 : 4, 12),
      child: Row(spacing: 12, children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style:
                      text.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
              if (onUrlTap != null)
                InkWell(
                  onTap: onUrlTap,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(url, style: urlStyle),
                  ),
                )
              else
                SelectableText(url, style: urlStyle),
            ],
          ),
        ),
        if (trailing != null) trailing,
      ]),
    );
  }

  Widget _buildError() => _hasRun
      ? GeneralErrorWidget(
          title: '测试未通过',
          errMsg: errorMsg,
          onRetry: _startTest,
        )
      : GeneralEmptyState(icon: Icons.edit_rounded, title: errorMsg);

  Widget _buildDiagnostics(List<String> diagnostics) {
    if (diagnostics.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          Text(
            '跳过 ${diagnostics.length} 个节点',
            style: text.titleSmall?.copyWith(color: colors.onErrorContainer),
          ),
          for (final message in diagnostics)
            SelectableText(
              message,
              style: text.bodySmall?.copyWith(color: colors.onErrorContainer),
            ),
        ],
      ),
    );
  }

  /// Two icon buttons at the right of a result card title: in-app browse and open externally (only XPath mode has a link).
  Widget _buildSrcActions(SearchItem item, ThemeData theme) {
    if (plugin.searchMode == RuleMode.api) {
      return const SizedBox.shrink();
    }
    final colors = theme.colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _episodeActionButton(
          tooltip: '内部浏览',
          icon: Icons.travel_explore_rounded,
          onPressed:
              isTesting ? null : () => _openUrlInternal(item.src, item.name),
          background: colors.secondaryContainer,
          foreground: colors.onSecondaryContainer,
        ),
        const SizedBox(width: 4),
        _episodeActionButton(
          tooltip: '外部打开',
          icon: Icons.open_in_new,
          onPressed: isTesting ? null : () => _openUrlExternal(item.src),
          background: colors.secondaryContainer,
          foreground: colors.onSecondaryContainer,
        ),
      ],
    );
  }

  /// Opens a page in the in-app browser, honoring the source UA and direct-connection setting.
  void _openUrlInternal(String url, String title) {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => InternalBrowserPage(
          url: url,
          title: title,
          userAgent: plugin.userAgent,
          directConnection: plugin.directConnection,
        ),
      ),
    );
  }

  /// Hands the link to the system browser.
  Future<void> _openUrlExternal(String url) async {
    try {
      if (await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (error) {
      KazumiLogger().w('PluginTestPage: failed to open url', error: error);
    }
    if (mounted) {
      KazumiDialog.showToast(context: context, message: '无法打开浏览器');
    }
  }

  /// Icon buttons in the top-right corner of an episode card; all three share size and corner radius.
  Widget _episodeActionButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
    required Color background,
    required Color foreground,
  }) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon),
      iconSize: 18,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      style: IconButton.styleFrom(
        foregroundColor: foreground,
        backgroundColor: background,
        disabledBackgroundColor: background.withValues(alpha: 0.4),
      ),
    );
  }

  /// Copies a text (episode link, result link) to the clipboard.
  Future<void> _copyUrl(String url) async {
    try {
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '链接已复制');
      }
    } catch (error) {
      KazumiLogger().w('PluginTestPage: failed to copy url', error: error);
      if (mounted) {
        KazumiDialog.showToast(context: context, message: '复制失败，请重试');
      }
    }
  }

  /// Opens the episode link in the in-app browser.
  void _openEpisodeInternal(Road road, int index) {
    _openUrlInternal(road.data[index], road.identifier[index]);
  }

  /// Opens the episode link in the system browser.
  Future<void> _openEpisodeExternal(Road road, int index) async {
    await _openUrlExternal(road.data[index]);
  }

  /// Test playback: jumps into the player with the already-resolved road, positioned at the tapped episode.
  ///
  /// Danmaku and discussion need a Bangumi subject id, so the anime name is searched on Bangumi
  /// and the first real hit is passed in; without one a synthetic entry is used (no danmaku/discussion).
  Future<void> _startTestPlayback(Road road, int index) async {
    final data = searchRes?.data;
    if (data == null || data.isEmpty) {
      KazumiDialog.showToast(context: context, message: '请先解析出搜索结果');
      return;
    }
    final itemIndex = _selectedItemIndex;
    if (itemIndex < 0 || itemIndex >= data.length) {
      KazumiDialog.showToast(context: context, message: '请先选择一条搜索结果');
      return;
    }
    final roads = chapters;
    if (roads == null || roads.isEmpty) {
      KazumiDialog.showToast(context: context, message: '请先解析播放线路');
      return;
    }
    final roadIndex = roads.indexOf(road);
    final item = data[itemIndex];
    final rawName = item.name.trim().isEmpty ? plugin.name : item.name.trim();

    BangumiItem? matched;
    await dialogs.run((task) async {
      matched = await task.loading<BangumiItem?>(
        title: '测试播放',
        message: '正在关联 Bangumi 条目…',
        action: () async {
          try {
            final page = await BangumiApi.bangumiSearch(rawName, limit: 10);
            final items = page?.items ?? const <BangumiItem>[];
            return items.isEmpty ? null : items.first;
          } catch (error) {
            KazumiLogger()
                .w('PluginTestPage: bangumi search failed', error: error);
            return null;
          }
        },
      );
    });
    if (!mounted) return;

    final matchedItem = matched;
    final bangumiItem = matchedItem ??
        BangumiItem(
          id: 0,
          type: 2,
          name: rawName,
          nameCn: rawName,
          summary: '',
          airDate: '',
          airWeekday: 0,
          rank: 0,
          images: const {},
          tags: const [],
          alias: const [],
          ratingScore: 0,
          votes: 0,
          votesCount: const [],
          info: '',
        );
    if (matchedItem == null) {
      KazumiDialog.showToast(
        context: context,
        message: '没匹配到 Bangumi 条目，弹幕与讨论不可用',
      );
    }
    final title = matchedItem == null
        ? rawName
        : (matchedItem.nameCn.isNotEmpty
            ? matchedItem.nameCn
            : matchedItem.name);
    context.pushNamed(
      '/video/',
      arguments: OnlineVideoPlaybackArgs(
        bangumiItem: bangumiItem,
        plugin: plugin,
        title: title,
        src: item.src,
        roads: roads,
        initialEpisode: index + 1,
        initialRoad: roadIndex < 0 ? 0 : roadIndex,
        pinInitialEpisode: true,
      ),
    );
  }

  /// Expands JSON in the response into indented multi-line text; HTML is returned as-is.
  ///
  /// Decided by content rather than search/chapter mode: only a first character of `{` or `[`
  /// triggers parsing, so HTML responses (starting with `<`) are never mangled.
  String _formattedRaw(String raw) {
    final trimmed = raw.trimLeft();
    if (trimmed.isEmpty) return raw;
    final head = trimmed.codeUnitAt(0);
    if (head != 0x7B && head != 0x5B) return raw; // '{' or '['
    try {
      return const JsonEncoder.withIndent('  ').convert(jsonDecode(raw));
    } catch (_) {
      return raw;
    }
  }
}

class _StageTile extends StatelessWidget {
  const _StageTile({
    required this.icon,
    required this.value,
    required this.label,
    required this.status,
    required this.selected,
    required this.vertical,
    required this.first,
    required this.last,
    required this.onTap,
    this.elapsedMs,
  });

  final IconData icon;
  final String? value;
  final String label;
  final int? elapsedMs;
  final _StageStatus status;
  final bool selected;
  final bool vertical;
  final bool first;
  final bool last;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final failed = status == _StageStatus.failed;
    final (background, foreground) = failed
        ? (colors.errorContainer, colors.onErrorContainer)
        : selected
            ? (colors.tertiaryContainer, colors.onTertiaryContainer)
            : (colors.surfaceContainerLow, colors.onSurface);
    final figure = SizedBox(
      height: MediaQuery.textScalerOf(context).scale(40),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: switch (value) {
          _ when status == _StageStatus.running =>
            const LoadingIndicator(size: 36),
          null => Icon(icon, size: 28, color: colors.onSurfaceVariant),
          final value => FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: (vertical ? text.headlineSmall : text.headlineLarge)
                    ?.copyWith(color: foreground, fontWeight: FontWeight.w700),
              ),
            ),
        },
      ),
    );
    final caption = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(label, style: text.labelLarge?.copyWith(color: foreground)),
    );
    return Semantics(
      selected: selected,
      child: SpringBuilder(
        value: selected ? 1 : 0,
        spring: ExpressiveMotion.fastSpatial,
        builder: (context, progress, child) {
          Radius radius(bool outer) => Radius.circular(
              (outer ? 16 : 4) * (1 - progress) + 28 * progress);
          return Material(
            color: background,
            borderRadius: BorderRadius.only(
              topLeft: radius(first),
              topRight: radius(vertical ? first : last),
              bottomLeft: radius(vertical ? last : first),
              bottomRight: radius(last),
            ),
            clipBehavior: Clip.antiAlias,
            child: child,
          );
        },
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: vertical
                ? const EdgeInsets.symmetric(horizontal: 24, vertical: 20)
                : const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                figure,
                caption,
                if (elapsedMs != null)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      '返回时间：$elapsedMs ms',
                      style: text.labelSmall?.copyWith(
                        color: _elapsedColor(elapsedMs, foreground),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CodePanel extends StatefulWidget {
  const _CodePanel({
    required this.title,
    required this.code,
    this.height = 360,
  });

  final String title;
  final String code;
  final double height;

  @override
  State<_CodePanel> createState() => _CodePanelState();
}

class _CodePanelState extends State<_CodePanel> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.code));
      if (mounted) KazumiDialog.showToast(context: context, message: '已复制');
    } catch (_) {
      if (mounted) KazumiDialog.showToast(context: context, message: '复制失败，请重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 4, 0),
            child: Row(children: [
              Expanded(child: Text(widget.title, style: text.titleSmall)),
              IconButton(
                tooltip: '复制${widget.title}',
                onPressed: _copy,
                icon: const Icon(Icons.copy_rounded, size: 20),
              ),
            ]),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.height),
            child: Scrollbar(
              controller: _scroll,
              child: SingleChildScrollView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: SelectableText(widget.code,
                    style: text.bodySmall?.copyWith(fontFamily: 'monospace')),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
