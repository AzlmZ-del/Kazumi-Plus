import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_widgets.dart';

void main() {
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
