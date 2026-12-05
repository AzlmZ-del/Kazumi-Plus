import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/bean/widget/split_list_row.dart';
import 'package:kazumi/modules/bangumi/episode_item.dart';
import 'package:kazumi/pages/info/info_episodes_view.dart';

EpisodeInfo _episode({
  required int id,
  required num episode,
  String name = '',
  String nameCn = '',
  String desc = '',
  String airDate = '2026-10-09',
  String duration = '00:23:40',
  int commentCount = 12,
}) {
  return EpisodeInfo(
    id: id,
    episode: episode,
    type: 0,
    name: name,
    nameCn: nameCn,
    desc: desc,
    airDate: airDate,
    duration: duration,
    commentCount: commentCount,
  );
}

Widget _buildTestHarness(
  List<EpisodeInfo> episodes, {
  bool disableAnimations = false,
}) {
  return MaterialApp(
    theme: ThemeData(
      useMaterial3: true,
      colorSchemeSeed: const Color(0xFF4B5C92),
    ),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(disableAnimations: disableAnimations),
      child: child!,
    ),
    home: Scaffold(
      body: NestedScrollView(
        headerSliverBuilder: (context, innerBoxIsScrolled) => [
          SliverOverlapAbsorber(
            handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            sliver: const SliverToBoxAdapter(child: SizedBox(height: 16)),
          ),
        ],
        body: InfoEpisodesView(
          subjectTitle: '某暗部的少女共栖',
          episodes: episodes,
          isLoading: false,
          hasLoaded: true,
          hasError: false,
          requiresLogin: false,
          onRetry: () async {},
        ),
      ),
    ),
  );
}

RoundedRectangleBorder _rowShape(WidgetTester tester, int rowIndex) {
  final splitRowFinder = find.byType(SplitListRow).at(rowIndex);
  final material = tester.widget<Material>(
    find.descendant(of: splitRowFinder, matching: find.byType(Material)).first,
  );
  return material.shape! as RoundedRectangleBorder;
}

void main() {
  testWidgets(
    'expands inline like sync ExpansionTile without altering card chrome',
    (tester) async {
      final episodes = [
        _episode(
          id: 101,
          episode: 1,
          name: 'アイテム',
          nameCn: '道具（ITEM）',
          desc: '第一集简介内容',
        ),
        _episode(
          id: 102,
          episode: 2,
          name: '絹旗最愛',
          nameCn: '绢旗最爱（新人）',
          desc: '第二集详细剧情梗概与制作人员信息。',
        ),
        _episode(id: 103, episode: 3, name: 'フレンダ', nameCn: '芙兰达', desc: ''),
      ];

      await tester.pumpWidget(_buildTestHarness(episodes));
      await tester.pumpAndSettle();

      // Scroll first to verify CustomScrollView PageStorageKey does not collide
      // with per-row Expansible PageStorageKeys.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -40));
      await tester.pumpAndSettle();

      // Only episodes with a non-empty summary render the chevron.
      expect(find.byIcon(Icons.chevron_right_rounded), findsNWidgets(2));
      expect(find.text('第二集详细剧情梗概与制作人员信息。'), findsNothing);

      final restingShape = _rowShape(tester, 1);
      final restingRadius = restingShape.borderRadius as BorderRadius;
      expect(restingRadius.topLeft.x, closeTo(4, 0.01));
      expect(restingShape.side, BorderSide.none);

      // Tap header to expand; card outer shape and border stay untouched.
      await tester.tap(find.text('绢旗最爱（新人）'));
      await tester.pumpAndSettle();

      final expandedShape = _rowShape(tester, 1);
      final expandedRadius = expandedShape.borderRadius as BorderRadius;
      expect(expandedRadius.topLeft.x, closeTo(4, 0.01));
      expect(expandedShape.side, BorderSide.none);
      expect(find.text('絹旗最愛'), findsOneWidget);
      expect(find.text('第二集详细剧情梗概与制作人员信息。'), findsOneWidget);

      // Tapping inside the expanded summary body does not collapse the card.
      await tester.tap(find.text('第二集详细剧情梗概与制作人员信息。'));
      await tester.pumpAndSettle();
      expect(find.text('第二集详细剧情梗概与制作人员信息。'), findsOneWidget);

      // Tapping the header collapses and unmounts the body.
      await tester.tap(find.text('绢旗最爱（新人）'));
      await tester.pumpAndSettle();
      expect(find.text('第二集详细剧情梗概与制作人员信息。'), findsNothing);
    },
  );

  testWidgets('honors reduced motion by toggling immediately', (tester) async {
    final episodes = [
      _episode(
        id: 201,
        episode: 1,
        name: '道具（ITEM）',
        nameCn: '道具（ITEM）',
        desc: '无动画模式下的单集简介。',
      ),
    ];

    await tester.pumpWidget(
      _buildTestHarness(episodes, disableAnimations: true),
    );
    await tester.pump();

    await tester.tap(find.text('道具（ITEM）'));
    await tester.pump();

    expect(find.text('道具（ITEM）'), findsOneWidget);
    expect(find.text('无动画模式下的单集简介。'), findsOneWidget);

    await tester.tap(find.text('道具（ITEM）'));
    await tester.pump();

    expect(find.text('无动画模式下的单集简介。'), findsNothing);
  });
}
