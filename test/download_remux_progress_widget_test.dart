import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_widgets.dart';
import 'package:kazumi/utils/format.dart';

void main() {
  testWidgets('episode details wrap above actions on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final episode = DownloadEpisode(
      1,
      '第01集',
      0,
      DownloadStatus.downloading,
      0.38,
      269,
      103,
      '/downloads/playlist.m3u8',
      '/downloads',
      '',
      DateTime(2026),
      '',
      100,
      '/episode/1',
    );
    const details = '38% · 103/269 分片 · 3.0 MB/s';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 328,
            child: DownloadEpisodeTile(
              episode: episode,
              statusText: details,
              actions: [
                IconButton(onPressed: () {}, icon: const Icon(Icons.pause)),
                IconButton(onPressed: () {}, icon: const Icon(Icons.delete)),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text(details), findsOneWidget);
    expect(find.byIcon(Icons.pause), findsOneWidget);
    expect(find.byIcon(Icons.delete), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.38,
    );
  });

  testWidgets(
    'converting episode shows its own percentage and a determinate bar',
    (tester) async {
      final episode = DownloadEpisode(
        2,
        '第02集',
        0,
        DownloadStatus.converting,
        0.67,
        3,
        3,
        '/downloads/playlist.m3u8',
        '/downloads',
        '',
        DateTime(2026),
        '',
        100,
        '/episode/2',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DownloadEpisodeTile(
              episode: episode,
              statusText: '67% · 转换 MP4（保留弹幕）',
            ),
          ),
        ),
      );

      expect(find.text('67% · 转换 MP4（保留弹幕）'), findsOneWidget);
      final horizontal = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(horizontal.value, 0.67);
      // The row already carries a progress bar, so the badge must not add a ring.
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('02'), findsOneWidget);
      final convertingIcon = find.byIcon(Icons.swap_horiz_rounded);
      expect(convertingIcon, findsOneWidget);
      final badge = tester.getRect(find.text('02'));
      final iconRect = tester.getRect(convertingIcon);
      expect(iconRect.center.dx, greaterThan(badge.center.dx));
      expect(iconRect.center.dy, greaterThan(badge.center.dy));
      expect(find.byIcon(Icons.arrow_downward_rounded), findsNothing);
    },
  );

  testWidgets('converting row shows the segment count on its own line', (
    tester,
  ) async {
    final episode = DownloadEpisode(
      2,
      '第02集',
      0,
      DownloadStatus.converting,
      0.4,
      392,
      0,
      '/downloads/playlist.m3u8',
      '/downloads',
      '',
      DateTime(2026),
      '',
      100,
      '/episode/2',
    );
    const progress = '40% · 转换 MP4（保留弹幕）';
    const detail = '分片 156/392';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 328,
            child: DownloadEpisodeTile(
              episode: episode,
              statusText: progress,
              detailText: detail,
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text(progress), findsOneWidget);
    expect(find.text(detail), findsOneWidget);
    expect(
      tester.getRect(find.text(detail)).top,
      greaterThan(tester.getRect(find.text(progress)).top),
    );
  });

  testWidgets('downloading episode keeps its own icon in the same corner', (
    tester,
  ) async {
    final episode = DownloadEpisode(
      1,
      '第01集',
      0,
      DownloadStatus.downloading,
      0.38,
      269,
      103,
      '/downloads/playlist.m3u8',
      '/downloads',
      '',
      DateTime(2026),
      '',
      100,
      '/episode/1',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DownloadEpisodeTile(
            episode: episode,
            statusText: '38% · 103/269 分片',
          ),
        ),
      ),
    );

    final downloadingIcon = find.byIcon(Icons.arrow_downward_rounded);
    expect(downloadingIcon, findsOneWidget);
    final badge = tester.getRect(find.text('01'));
    final iconRect = tester.getRect(downloadingIcon);
    expect(iconRect.center.dx, greaterThan(badge.center.dx));
    expect(iconRect.center.dy, greaterThan(badge.center.dy));
    expect(find.byIcon(Icons.swap_horiz_rounded), findsNothing);
  });

  testWidgets('only in-progress icons animate', (tester) async {
    DownloadEpisode episodeOf(int status) => DownloadEpisode(
      1,
      '第01集',
      0,
      status,
      0.4,
      10,
      4,
      '/downloads/playlist.m3u8',
      '/downloads',
      '',
      DateTime(2026),
      '',
      100,
      '/episode/1',
    );

    Future<bool> moves(int status, IconData icon) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DownloadEpisodeTile(
              episode: episodeOf(status),
              statusText: '状态',
            ),
          ),
        ),
      );
      final first = <double>[];
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 137));
        first.add(
          tester
              .renderObject<RenderBox>(find.byIcon(icon))
              .getTransformTo(null)
              .storage
              .reduce((a, b) => a + b),
        );
      }
      // A looping animation passes through the same pose twice; any change
      // across the samples proves it is moving.
      return first.toSet().length > 1;
    }

    expect(
      await moves(DownloadStatus.converting, Icons.swap_horiz_rounded),
      isTrue,
    );
    expect(
      await moves(DownloadStatus.resolving, Icons.hourglass_empty_rounded),
      isTrue,
    );
    expect(
      await moves(DownloadStatus.downloading, Icons.arrow_downward_rounded),
      isTrue,
    );

    // Resting states must stay still.
    for (final entry in <int, IconData>{
      DownloadStatus.pending: Icons.schedule_rounded,
      DownloadStatus.paused: Icons.pause_rounded,
      DownloadStatus.failed: Icons.error_outline_rounded,
    }.entries) {
      expect(
        await moves(entry.key, entry.value),
        isFalse,
        reason: '${entry.key} must not animate',
      );
    }
  });

  testWidgets('badge shows the episode number instead of a check mark', (
    tester,
  ) async {
    final episode = DownloadEpisode(
      7,
      '第07集',
      0,
      DownloadStatus.completed,
      1,
      3,
      3,
      '/downloads/playlist.m3u8',
      '/downloads',
      '',
      DateTime(2026),
      '',
      100,
      '/episode/7',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DownloadEpisodeTile(
            episode: episode,
            statusText: '已完成 · 100 B',
          ),
        ),
      ),
    );

    expect(find.text('07'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNothing);
  });

  testWidgets('downloading row keeps progress and size on separate lines', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final episode = DownloadEpisode(
      4,
      '没有未实现损失最棒了',
      0,
      DownloadStatus.downloading,
      1,
      325,
      324,
      '/downloads/playlist.m3u8',
      '/downloads',
      '',
      DateTime(2026),
      '',
      448 * 1024 * 1024,
      '/episode/4',
    );
    const progress = '100%';
    final detail =
        '${episode.downloadedSegments}/${episode.totalSegments} 分片 · '
        '${formatBytes(episode.totalBytes)} 已下载 · '
        '${formatSpeed(31.4 * 1024 * 1024)}';

    Future<void> pumpAt(double width) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: DownloadEpisodeTile(
              episode: episode,
              statusText: progress,
              detailText: detail,
              actions: [
                IconButton(onPressed: () {}, icon: const Icon(Icons.pause)),
                IconButton(onPressed: () {}, icon: const Icon(Icons.delete)),
              ],
            ),
          ),
        ),
      ),
    );

    await pumpAt(360);
    expect(tester.takeException(), isNull);
    expect(find.text(progress), findsOneWidget);
    expect(find.text(detail), findsOneWidget);

    // No blank row between the title and the status line, no wrapped line at
    // any width, and the detail line never reaches the buttons or the bar.
    for (var width = 300.0; width <= 420.0; width += 4) {
      await pumpAt(width);
      final progressHeight = tester
          .renderObject<RenderParagraph>(find.text(progress))
          .size
          .height;
      final detailHeight = tester
          .renderObject<RenderParagraph>(find.text(detail))
          .size
          .height;
      expect(progressHeight, 17, reason: 'progress wrapped at $width');
      expect(detailHeight, 17, reason: 'detail wrapped at $width');

      final title = tester.getRect(find.text('没有未实现损失最棒了'));
      final progressRect = tester.getRect(find.text(progress));
      final detailRect = tester.getRect(find.text(detail));
      final bar = tester.getRect(find.byType(LinearProgressIndicator));
      final button = tester.getRect(find.byIcon(Icons.delete));
      expect(
        progressRect.top - title.bottom,
        lessThan(8),
        reason: 'blank row appeared at $width',
      );
      expect(detailRect.top, greaterThan(progressRect.top));
      expect(
        detailRect.bottom,
        lessThanOrEqualTo(bar.top),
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
    final episode = DownloadEpisode(
      3,
      '第03集',
      0,
      DownloadStatus.completed,
      1,
      3,
      3,
      '/downloads/playlist.m3u8',
      '/downloads',
      '',
      DateTime(2026),
      'PlatformException(REMUX_FAILED, Cannot find sync byte. Most likely not a Transport Stream. {contentIsMalformed=true, dataType=1}, null, null)',
      100,
      '/episode/3',
    );
    final details = '已下载 · ${episode.errorMessage}';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 328,
            child: DownloadEpisodeTile(
              episode: episode,
              statusText: details,
              actions: [
                IconButton(
                  onPressed: () {},
                  icon: const Icon(Icons.play_circle_outline),
                ),
              ],
            ),
          ),
        ),
      ),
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
}
