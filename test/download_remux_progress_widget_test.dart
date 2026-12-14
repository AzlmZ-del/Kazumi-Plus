import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/download/download_page.dart';
import 'package:kazumi/pages/download/download_widgets.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/format.dart';
import 'package:mobx/mobx.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

DownloadEpisode _episode(
  int status, {
  int number = 1,
  String? title,
  double progress = 1,
  int total = 3,
  int downloaded = 3,
  int bytes = 100,
  String error = '',
}) => DownloadEpisode(
  number,
  title ?? '第${number.toString().padLeft(2, '0')}集',
  0,
  status,
  progress,
  total,
  downloaded,
  '/downloads/playlist.m3u8',
  '/downloads',
  '',
  DateTime(2026),
  error,
  bytes,
  '/episode/$number',
);

DownloadEpisode _downloading() => _episode(
  DownloadStatus.downloading,
  progress: 0.38,
  total: 269,
  downloaded: 103,
);

void _setScreen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpTile(
  WidgetTester tester,
  DownloadEpisode episode,
  String status, {
  String? detail,
  double? width,
  List<IconData> actions = const [],
}) {
  final tile = DownloadEpisodeTile(
    episode: episode,
    statusText: status,
    detailText: detail,
    actions: [
      for (final icon in actions)
        IconButton(onPressed: () {}, icon: Icon(icon)),
    ],
  );
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: width == null ? tile : SizedBox(width: width, child: tile),
      ),
    ),
  );
}

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _ConvertingDownloads implements DownloadController {
  _ConvertingDownloads(this.segments);

  final (int, int) segments;
  late final DownloadRecord record = DownloadRecord(7, 'Anime', '', 'source', {
    4:
        _episode(
            DownloadStatus.converting,
            progress: 0.99,
            total: 325,
            downloaded: 325,
            bytes: 0,
          )
          ..completedAt = null
          ..storageSlot = 4,
  }, DateTime(2026));

  @override
  final recordKeys = ObservableList<String>()..add('source_7');

  @override
  void refreshRecords() {}

  @override
  DownloadRecord? getRecordSnapshot(String key) => record;

  @override
  (int, int)? getRemuxSegments(
    int bangumiId,
    String pluginName,
    int taskNumber,
  ) => segments;

  @override
  double getSpeed(int bangumiId, String pluginName, int taskNumber) => 0;

  @override
  bool get supportsMp4Conversion => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const downloadActions = [Icons.pause, Icons.delete];
  final bar = find.byType(LinearProgressIndicator);
  testWidgets('episode details wrap above actions on a narrow screen', (
    tester,
  ) async {
    _setScreen(tester, const Size(360, 720));
    const details = '38% · 103/269 分片 · 3.0 MB/s';
    await _pumpTile(
      tester,
      _downloading(),
      details,
      width: 328,
      actions: downloadActions,
    );

    expect(tester.takeException(), isNull);
    expect(find.text(details), findsOneWidget);
    expect(find.byIcon(Icons.pause), findsOneWidget);
    expect(find.byIcon(Icons.delete), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(bar).value, 0.38);
  });

  for (final (episode, status, number, icon, otherIcon) in [
    (
      _episode(DownloadStatus.converting, number: 2, progress: 0.67),
      '67% · 转换 MP4（保留弹幕）',
      '02',
      Icons.swap_horiz_rounded,
      Icons.arrow_downward_rounded,
    ),
    (
      _downloading(),
      '38% · 103/269 分片',
      '01',
      Icons.arrow_downward_rounded,
      Icons.swap_horiz_rounded,
    ),
  ]) {
    testWidgets('$status shows a determinate bar and a corner icon', (
      tester,
    ) async {
      await _pumpTile(tester, episode, status);
      expect(find.text(status), findsOneWidget);
      expect(
        tester.widget<LinearProgressIndicator>(bar).value,
        episode.progressPercent,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text(number), findsOneWidget);
      expect(find.byIcon(icon), findsOneWidget);
      final badge = tester.getRect(find.text(number));
      final iconRect = tester.getRect(find.byIcon(icon));
      expect(iconRect.center.dx, greaterThan(badge.center.dx));
      expect(iconRect.center.dy, greaterThan(badge.center.dy));
      expect(find.byIcon(otherIcon), findsNothing);
    });
  }

  testWidgets('converting row shows the segment count on its own line', (
    tester,
  ) async {
    final episode = _episode(
      DownloadStatus.converting,
      number: 2,
      progress: 0.4,
      total: 392,
      downloaded: 0,
    );
    const progress = '40% · 转换 MP4（保留弹幕）';
    const detail = '分片 156/392';
    await _pumpTile(tester, episode, progress, detail: detail, width: 328);

    expect(tester.takeException(), isNull);
    expect(find.text(progress), findsOneWidget);
    expect(find.text(detail), findsOneWidget);
    expect(
      tester.getRect(find.text(detail)).top,
      greaterThan(tester.getRect(find.text(progress)).top),
    );
  });

  testWidgets('only in-progress icons animate', (tester) async {
    for (final (status, icon, animated) in [
      (DownloadStatus.converting, Icons.swap_horiz_rounded, true),
      (DownloadStatus.resolving, Icons.hourglass_empty_rounded, true),
      (DownloadStatus.downloading, Icons.arrow_downward_rounded, true),
      (DownloadStatus.pending, Icons.schedule_rounded, false),
      (DownloadStatus.paused, Icons.pause_rounded, false),
      (DownloadStatus.failed, Icons.error_outline_rounded, false),
    ]) {
      final episode = _episode(status, progress: 0.4, total: 10, downloaded: 4);
      await _pumpTile(tester, episode, '状态');
      // A looping animation can return to its initial pose between samples.
      final poses = <double>{};
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 137));
        poses.add(
          tester
              .renderObject<RenderBox>(find.byIcon(icon))
              .getTransformTo(null)
              .storage
              .reduce((a, b) => a + b),
        );
      }
      expect(poses.length > 1, animated, reason: 'status $status');
    }
  });

  testWidgets('badge shows the episode number instead of a check mark', (
    tester,
  ) async {
    await _pumpTile(
      tester,
      _episode(DownloadStatus.completed, number: 7),
      '已完成 · 100 B',
    );
    expect(find.text('07'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
  });

  testWidgets('downloading row keeps progress and size on separate lines', (
    tester,
  ) async {
    _setScreen(tester, const Size(360, 720));
    final episode = _episode(
      DownloadStatus.downloading,
      number: 4,
      title: '没有未实现损失最棒了',
      total: 325,
      downloaded: 324,
      bytes: 448 * 1024 * 1024,
    );
    const progress = '100%';
    final detail =
        '${episode.downloadedSegments}/${episode.totalSegments} 分片 · '
        '${formatBytes(episode.totalBytes)} 已下载 · '
        '${formatSpeed(31.4 * 1024 * 1024)}';

    Future<void> pumpAt(double width) => _pumpTile(
      tester,
      episode,
      progress,
      detail: detail,
      width: width,
      actions: downloadActions,
    );

    await pumpAt(360);
    expect(tester.takeException(), isNull);
    expect(find.text(progress), findsOneWidget);
    expect(find.text(detail), findsOneWidget);

    for (var width = 300.0; width <= 420.0; width += 4) {
      await pumpAt(width);
      final title = tester.getRect(find.text('没有未实现损失最棒了'));
      final progressRect = tester.getRect(find.text(progress));
      final detailRect = tester.getRect(find.text(detail));
      final barRect = tester.getRect(bar);
      final button = tester.getRect(find.byIcon(Icons.delete));
      expect(progressRect.height, 17, reason: 'progress wrapped at $width');
      expect(detailRect.height, 17, reason: 'detail wrapped at $width');
      expect(
        progressRect.top - title.bottom,
        lessThan(8),
        reason: 'blank row appeared at $width',
      );
      expect(detailRect.top, greaterThan(progressRect.top));
      expect(
        detailRect.bottom,
        lessThanOrEqualTo(barRect.top),
        reason: 'detail line reached the progress bar at $width',
      );
      expect(
        detailRect.top >= button.bottom || detailRect.right <= button.left,
        isTrue,
        reason: 'detail line overlapped the buttons at $width',
      );
    }
  });

  testWidgets('speed value and unit stay on one line in a narrow row', (
    tester,
  ) async {
    const details = '54% · 210/392 分片 · ';
    final speed = formatSpeed(10.2 * 1024 * 1024);
    final text = '$details$speed';
    final speedStart = details.length;
    var checkedWidths = 0;

    // Narrow rows used to break after the "/" of "MB/s", orphaning the "s".
    for (var width = 100.0; width <= 320.0; width += 2) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: const TextStyle(fontSize: 12)),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: width);

      double? speedTop;
      var wrapped = false;
      for (var i = speedStart; i < text.length; i++) {
        final boxes = painter.getBoxesForSelection(
          TextSelection(baseOffset: i, extentOffset: i + 1),
        );
        if (boxes.isEmpty) continue;
        speedTop ??= boxes.first.top;
        if ((boxes.first.top - speedTop).abs() > 0.5) wrapped = true;
      }
      painter.dispose();
      if (speedTop == null) continue;
      checkedWidths++;
      expect(wrapped, isFalse, reason: 'speed split at width $width');
    }
    expect(checkedWidths, greaterThan(0));
  });

  testWidgets('long status text collapses and expands on tap', (tester) async {
    final episode = _episode(
      DownloadStatus.completed,
      number: 3,
      error:
          'PlatformException(REMUX_FAILED, Cannot find sync byte. Most likely not a Transport Stream. {contentIsMalformed=true, dataType=1}, null, null)',
    );
    final details = '已下载 · ${episode.errorMessage}';
    await _pumpTile(
      tester,
      episode,
      details,
      width: 328,
      actions: const [Icons.play_circle_outline],
    );

    final collapsed = tester.widget<Text>(find.text(details));
    expect(collapsed.maxLines, 2);
    expect(collapsed.overflow, TextOverflow.ellipsis);

    await tester.tap(find.text(details));
    await tester.pumpAndSettle();

    final expanded = tester.widget<Text>(find.text(details));
    expect(expanded.maxLines, isNull);
    expect(expanded.overflow, isNull);
  });

  group('DownloadPage remux details', () {
    late Directory root;
    late PathProviderPlatform oldPaths;
    setUpAll(() async {
      root = await Directory.systemTemp.createTemp('kazumi-remux-detail-');
      oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      Hive.init(root.path);
      await GStorage.init();
    });
    tearDownAll(() async {
      await Hive.close();
      PathProviderPlatform.instance = oldPaths;
      await root.delete(recursive: true);
    });

    const cleanup = '转换完毕，正在删除分片';
    for (final (segments, expected, absent) in [
      ((111, 325), '分片 · 111/325', cleanup),
      ((325, 325), cleanup, '分片 · '),
    ]) {
      testWidgets('shows $expected', (tester) async {
        _setScreen(tester, const Size(393, 852));
        await tester.pumpWidget(
          MaterialApp(
            home: DownloadPage(controller: _ConvertingDownloads(segments)),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text(expected), findsOneWidget);
        expect(find.textContaining(absent), findsNothing);
      });
    }
  });
}
