import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_widgets.dart';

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
    'converting episode shows its own percentage and determinate bars',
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
      final badge = tester.widget<CircularProgressIndicator>(
        find.byType(CircularProgressIndicator),
      );
      expect(badge.value, 0.67);
    },
  );
}
