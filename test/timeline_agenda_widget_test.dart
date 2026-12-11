import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/site_schedule.dart';
import 'package:kazumi/pages/timeline/platform_sheet.dart';
import 'package:kazumi/pages/timeline/timeline_agenda.dart';

BangumiItem _item(int id, {String nameCn = ''}) => BangumiItem(
  id: id,
  type: 2,
  name: 'name$id',
  nameCn: nameCn,
  summary: '',
  airDate: '2026-10-07',
  airWeekday: 3,
  rank: 0,
  images: const {},
  tags: const [],
  alias: const [],
  ratingScore: 8.1,
  votes: 0,
  votesCount: const [],
  info: '',
);

AgendaEntry _entry(
  int id, {
  int? hour,
  int? minute,
  String? label,
  String nameCn = '',
}) {
  final schedule = hour == null
      ? null
      : SiteSchedule(
          airTime: DateTime(2026, 11, 18, hour, minute ?? 0),
          platforms: const [
            SchedulePlatform(name: '動畫瘋', time: '21:30'),
            SchedulePlatform(name: 'Crunchyroll', time: '21:30'),
          ],
        );
  return AgendaEntry(
    item: _item(id, nameCn: nameCn),
    schedule: schedule,
    episodeLabel: label,
  );
}

Widget _host(
  List<AgendaGroup> groups, {
  void Function(AgendaEntry entry)? onPlatforms,
  DateTime Function() now = DateTime.now,
}) {
  return MaterialApp(
    home: Scaffold(
      body: CustomScrollView(
        slivers: [
          AgendaSliver(
            groups: groups,
            showRating: true,
            collectedIds: const {},
            onTap: (_) {},
            onPlatforms: onPlatforms ?? (_) {},
            now: now,
          ),
        ],
      ),
    ),
  );
}

void main() {
  testWidgets('built-in font times shrink within the unchanged time column', (
    tester,
  ) async {
    final font = FontLoader('MI_Sans_Regular')
      ..addFont(rootBundle.load('assets/fonts/MiSans-Regular.ttf'));
    await tester.runAsync(() async {
      await font.load();
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final groups = groupAgenda([
      _entry(1, hour: 16, minute: 30),
      _entry(2, hour: 21, minute: 0),
      _entry(3),
    ]);
    Widget host(String? family, double scale) => MaterialApp(
      theme: ThemeData(fontFamily: family),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: CustomScrollView(
          slivers: [
            AgendaSliver(
              groups: groups,
              showRating: true,
              collectedIds: const {},
              onTap: (_) {},
              onPlatforms: (_) {},
              now: () => DateTime(2026, 11, 18, 18),
            ),
          ],
        ),
      ),
    );
    for (final scale in [1.0, 1.5]) {
      await tester.pumpWidget(host(null, scale));
      await tester.pumpAndSettle();
      final columns = find.byKey(const ValueKey('agenda-axis-column'));
      final originalWidth = tester.getSize(columns.first).width;
      final originalDots = tester.getRect(
        find.byKey(const ValueKey('agenda-axis-dot')).first,
      );
      for (final family in [null, 'MI_Sans_Regular']) {
        await tester.pumpWidget(host(family, scale));
        await tester.pumpAndSettle();
        expect(tester.getSize(columns.first).width, originalWidth);
        expect(
          tester.getRect(find.byKey(const ValueKey('agenda-axis-dot')).first),
          originalDots,
        );
        for (final label in ['16:30', '21:00', '待定']) {
          final text = find.text(label);
          final column = find.ancestor(of: text, matching: columns).first;
          final dot = find.descendant(
            of: column,
            matching: find.byKey(const ValueKey('agenda-axis-dot')),
          );
          final paragraph = tester.renderObject<RenderParagraph>(text);
          expect(paragraph.didExceedMaxLines, isFalse);
          final visible = MatrixUtils.transformRect(
            paragraph.getTransformTo(null),
            Offset.zero & paragraph.size,
          );
          expect(visible.center.dy, closeTo(tester.getCenter(dot).dy, 0.01));
          if (label != '待定') {
            final fit = find
                .ancestor(of: text, matching: find.byType(FittedBox))
                .first;
            final box = tester.renderObject<RenderFittedBox>(fit);
            final bounds = MatrixUtils.transformRect(
              paragraph.getTransformTo(box),
              Offset.zero & paragraph.size,
            );
            expect(bounds.left, greaterThanOrEqualTo(-0.01));
            expect(bounds.right, lessThanOrEqualTo(box.size.width + 0.01));
          }
        }
        final colors = Theme.of(tester.element(find.text('待定'))).colorScheme;
        expect(
          tester.widget<Text>(find.text('待定')).style!.color,
          colors.primary,
        );
        expect(
          tester.widget<Text>(find.text('21:00')).style!.color,
          colors.primary,
        );
        expect(
          tester.widget<Text>(find.text('16:30')).style!.color,
          colors.onSurfaceVariant,
        );
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('渲染时刻、单集文案与平台行', (tester) async {
    await tester.pumpWidget(
      _host(
        groupAgenda([
          _entry(
            1,
            hour: 20,
            minute: 25,
            label: '第 7 话 · 潜入黑暗斗技场',
            nameCn: '乱世千金倪亚',
          ),
        ]),
      ),
    );
    await tester.pump();

    expect(find.text('20:25'), findsOneWidget);
    expect(find.text('乱世千金倪亚'), findsOneWidget);
    expect(find.text('第 7 话 · 潜入黑暗斗技场'), findsOneWidget);
    expect(find.text('動畫瘋  21:30 · 2个平台'), findsOneWidget);
    // A single entry does not show the same-time marker.
    expect(find.textContaining('同一时刻'), findsNothing);
  });

  testWidgets('同刻多部显示分组标识', (tester) async {
    await tester.pumpWidget(
      _host(
        groupAgenda([
          _entry(1, hour: 22, minute: 30, nameCn: 'A'),
          _entry(2, hour: 22, minute: 30, nameCn: 'B'),
        ]),
      ),
    );
    await tester.pump();

    expect(find.text('同一时刻 · 2部'), findsOneWidget);
    expect(find.text('22:30'), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
    expect(find.text('B'), findsOneWidget);
  });

  testWidgets('缺少档期时显示占位文案而不是空行', (tester) async {
    await tester.pumpWidget(_host(groupAgenda([_entry(1, nameCn: '无档期番')])));
    await tester.pump();

    expect(find.text('本集信息待公布'), findsOneWidget);
    expect(find.text('平台时间未确认'), findsOneWidget);
  });

  testWidgets('圆点与竖线中心对齐，且圆点完全落在时间轴列内不被裁切', (tester) async {
    await tester.pumpWidget(
      _host(groupAgenda([_entry(1, hour: 20, nameCn: 'A')])),
    );
    await tester.pump();

    final dotRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-dot')),
    );
    final lineRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-line')),
    );
    final columnRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-column')),
    );

    // The dot center and the line center must share the same x.
    expect(
      dotRect.center.dx,
      moreOrLessEquals(lineRect.center.dx, epsilon: 0.01),
    );
    // Stack clips by default: a dot that overflows the column width gets cut in half (a past bug).
    // Assert it lies fully inside the column, not merely that layout can compute it.
    expect(dotRect.right, lessThanOrEqualTo(columnRect.right + 0.01));
    expect(dotRect.left, greaterThanOrEqualTo(columnRect.left - 0.01));
    expect(dotRect.width, moreOrLessEquals(dotRect.height, epsilon: 0.01));
  });

  testWidgets('当前本地时间已到的节点及竖线变绿', (tester) async {
    var current = DateTime(2026, 11, 18, 20, 29, 59);
    final groups = groupAgenda([
      _entry(1, hour: 20, minute: 29, nameCn: '已到'),
      _entry(2, hour: 20, minute: 30, nameCn: '即将到达'),
      _entry(3, nameCn: '无时刻'),
    ]);
    await tester.pumpWidget(_host(groups, now: () => current));

    final colors = Theme.of(
      tester.element(find.byType(AgendaSliver)),
    ).colorScheme;
    final dots = find.byKey(const ValueKey('agenda-axis-dot'));
    final lines = find.byKey(const ValueKey('agenda-axis-line'));
    Color dotColor(int index) =>
        (tester.widget<Container>(dots.at(index)).decoration! as BoxDecoration)
            .color!;
    Color lineColor(int index) =>
        tester.widget<Container>(lines.at(index)).color!;

    expect(dotColor(0), Colors.green);
    expect(lineColor(0), Colors.green);
    expect(dotColor(1), colors.primary);
    expect(lineColor(1), colors.outlineVariant.withValues(alpha: .55));
    expect(dotColor(2), colors.primary);
    expect(lineColor(2), colors.outlineVariant.withValues(alpha: .55));

    current = DateTime(2026, 11, 18, 20, 30);
    await tester.pump(const Duration(seconds: 1));
    expect(dotColor(1), Colors.green);
    expect(lineColor(1), Colors.green);
  });

  testWidgets('纯数字集名不与集数重复（第 8 话 · 08）', (tester) async {
    // EpisodeLabelService treats `08` as a placeholder and strips it; this verifies the resulting label.
    await tester.pumpWidget(
      _host(groupAgenda([_entry(1, hour: 20, label: '第 8 话', nameCn: 'A')])),
    );
    await tester.pump();
    expect(find.text('第 8 话'), findsOneWidget);
    expect(find.textContaining('· 08'), findsNothing);
  });

  testWidgets('评分行：星级 + 一位小数分数，与分数同高', (tester) async {
    await tester.pumpWidget(
      _host(groupAgenda([_entry(1, hour: 20, nameCn: 'A')])),
    );
    await tester.pump();

    // The score inside the pill uses toStringAsFixed(1); the star icon and score share a row.
    expect(find.text('8.1'), findsOneWidget);
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    final starY = tester.getCenter(find.byIcon(Icons.star_rounded)).dy;
    final scoreY = tester.getCenter(find.text('8.1')).dy;
    expect(starY, moreOrLessEquals(scoreY, epsilon: 2));
  });

  testWidgets('平台行在最后一行，点击回调由页面弹窗处理', (tester) async {
    AgendaEntry? tapped;
    await tester.pumpWidget(
      _host(
        groupAgenda([_entry(1, hour: 20, nameCn: 'A')]),
        onPlatforms: (entry) => tapped = entry,
      ),
    );
    await tester.pump();

    final platformY = tester.getTopLeft(find.text('動畫瘋  21:30 · 2个平台')).dy;
    final ratingY = tester.getTopLeft(find.text('8.1')).dy;
    // The platform row must sit below the rating row.
    expect(platformY, greaterThan(ratingY));
    // The platform row is tappable via text only and no longer shows an arrow icon.
    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);

    await tester.tap(find.text('動畫瘋  21:30 · 2个平台'));
    await tester.pump();

    // No inline expansion anymore; the entry is handed to the page to show the sheet.
    expect(tapped?.item.id, 1);
    expect(find.text('Crunchyroll  21:30'), findsNothing);
  });

  testWidgets('评分不再被胶囊包裹', (tester) async {
    await tester.pumpWidget(
      _host(groupAgenda([_entry(1, hour: 20, nameCn: 'A')])),
    );
    await tester.pump();

    // The nearest Container/DecoratedBox wrapping the score must have no decoration.
    final scoreFinder = find.text('8.1');
    final containers = find.ancestor(
      of: scoreFinder,
      matching: find.byType(Container),
    );
    for (final element in containers.evaluate()) {
      final widget = element.widget as Container;
      expect(widget.decoration, isNull, reason: '评分不应再有胶囊背景');
      expect(widget.color, isNull, reason: '评分不应再有底色');
    }
  });

  testWidgets('单平台也只显示文字，不带箭头', (tester) async {
    final entry = AgendaEntry(
      item: _item(1, nameCn: 'A'),
      schedule: SiteSchedule(
        airTime: DateTime(2026, 11, 18, 21),
        platforms: const [SchedulePlatform(name: '動畫瘋', time: '21:00')],
      ),
    );
    await tester.pumpWidget(_host(groupAgenda([entry])));
    await tester.pump();

    expect(find.byIcon(Icons.chevron_right_rounded), findsNothing);
    expect(find.text('動畫瘋  21:00'), findsOneWidget);
  });

  testWidgets('没有时刻的组在圆点左边显示「待定」', (tester) async {
    await tester.pumpWidget(
      _host(
        groupAgenda([
          _entry(1, hour: 20, nameCn: '有时刻'),
          _entry(2, nameCn: '无时刻'),
        ]),
      ),
    );
    await tester.pump();

    expect(find.text('20:00'), findsOneWidget);
    final pending = find.byKey(const ValueKey('agenda-axis-pending'));
    expect(pending, findsOneWidget);
    // The key sits on the Text itself, so the label is asserted directly on this finder.
    expect(tester.widget<Text>(pending).data, '待定');

    // The placeholder must stay left of the dot (smaller x) and must not cover the axis line.
    final pendingRect = tester.getRect(pending);
    final dotRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-dot')).last,
    );
    expect(pendingRect.right, lessThanOrEqualTo(dotRect.left));
    // Single line, no wrapping; it must not overflow the time column on narrow screens.
    expect(tester.widget<Text>(pending).maxLines, 1);
  });

  testWidgets('窄屏下「待定」不溢出时刻列', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 780 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_host(groupAgenda([_entry(1, nameCn: '无时刻')])));
    await tester.pump();

    expect(tester.takeException(), isNull);
    final pendingRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-pending')),
    );
    final columnRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-column')),
    );
    expect(pendingRect.left, greaterThanOrEqualTo(columnRect.left - 0.01));
  });

  testWidgets('平台弹窗每个平台带「应用内」「外部浏览器」两个图标', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPlatformSheet(
                context: context,
                item: _item(1, nameCn: 'FX战士久留美'),
                schedule: SiteSchedule(
                  airTime: DateTime(2026, 11, 18, 20, 30),
                  platforms: const [
                    SchedulePlatform(
                      name: '動畫瘋',
                      time: '20:30',
                      url: 'https://ani.gamer.com.tw/animeRef.php?sn=1',
                      regions: ['TW'],
                    ),
                    SchedulePlatform(
                      name: 'Crunchyroll',
                      time: '20:30',
                      url: 'https://crunchyroll.com/a',
                    ),
                    // Platforms without a url should not get icons.
                    SchedulePlatform(name: 'Netflix', time: '20:30'),
                  ],
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('播放平台'), findsOneWidget);
    expect(find.text('FX战士久留美 · 3 个平台'), findsOneWidget);
    // Both url platforms get two icons each; the platform without a url only shows the no-link placeholder.
    expect(find.byIcon(Icons.travel_explore_rounded), findsNWidgets(2));
    expect(find.byIcon(Icons.open_in_new_rounded), findsNWidgets(2));
    expect(find.text('无链接'), findsOneWidget);
    expect(find.text('動畫瘋'), findsOneWidget);
    expect(find.text('20:30 · TW'), findsOneWidget);
  });

  testWidgets('时刻与「待定」都不被自身段落框裁切', (tester) async {
    await tester.pumpWidget(
      _host(
        groupAgenda([
          _entry(1, hour: 22, minute: 56, nameCn: '有时刻'),
          _entry(2, nameCn: '无时刻'),
        ]),
      ),
    );
    await tester.pump();

    // Rendered width must be >= the text's natural width; anything less means clipping (it looked like a white block over it in screenshots).
    double naturalWidth(String text) {
      final painter = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(text: text, style: const TextStyle(fontSize: 20)),
      )..layout();
      return painter.width;
    }

    final timeRect = tester.getRect(find.text('22:56'));
    expect(
      timeRect.width,
      greaterThanOrEqualTo(naturalWidth('22:56') - 0.5),
      reason: '时刻文字被裁切',
    );

    final pendingRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-pending')),
    );
    final pendingPainter = TextPainter(
      textDirection: TextDirection.ltr,
      text: const TextSpan(text: '待定', style: TextStyle(fontSize: 20)),
    )..layout();
    expect(
      pendingRect.width,
      greaterThanOrEqualTo(pendingPainter.width - 0.5),
      reason: '「待定」被裁切',
    );
    // Their right edges must align exactly: a direct result of the fixed text area plus topRight alignment.
    expect(
      timeRect.right,
      moreOrLessEquals(pendingRect.right, epsilon: 0.01),
      reason: '时刻与「待定」右边缘没对齐',
    );
    // The time font size must be no smaller than the pending placeholder: CJK glyphs are wider than tabular digits, so the latter must shrink to match.
    final pendingStyle = tester.widget<Text>(find.text('待定')).style!;
    final timeStyle = tester.widget<Text>(find.text('22:56')).style!;
    expect(timeStyle.fontSize, greaterThanOrEqualTo(pendingStyle.fontSize!));
  });

  testWidgets('圆点更大、竖线更粗，且仍完全落在列内', (tester) async {
    await tester.pumpWidget(
      _host(groupAgenda([_entry(1, hour: 22, minute: 56, nameCn: 'A')])),
    );
    await tester.pump();

    final dotRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-dot')),
    );
    final lineRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-line')),
    );
    final columnRect = tester.getRect(
      find.byKey(const ValueKey('agenda-axis-column')),
    );

    // Dot diameter 6, line width 1.5: more presence than the previous 5 / 1.0.
    expect(dotRect.width, moreOrLessEquals(6.0, epsilon: 0.01));
    expect(lineRect.width, moreOrLessEquals(1.5, epsilon: 0.01));
    // Centers still align.
    expect(
      dotRect.center.dx,
      moreOrLessEquals(lineRect.center.dx, epsilon: 0.01),
    );
    // Even enlarged, it must not cross the bounds and get clipped.
    expect(dotRect.right, lessThanOrEqualTo(columnRect.right + 0.01));
  });

  testWidgets('长标题与长文案不溢出', (tester) async {
    await tester.pumpWidget(
      _host(
        groupAgenda([
          _entry(
            1,
            hour: 20,
            label: '第 7 话 · ${'很长的标题' * 20}',
            nameCn: '很长的番名' * 20,
          ),
        ]),
      ),
    );
    await tester.pump();
    // Overflow is reported by Flutter as an exception, so the tester fails directly.
    expect(tester.takeException(), isNull);
  });
}
