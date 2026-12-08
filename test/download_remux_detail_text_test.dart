import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:mobx/mobx.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:kazumi/modules/download/download_module.dart';
import 'package:kazumi/pages/download/download_controller.dart';
import 'package:kazumi/pages/download/download_page.dart';
import 'package:kazumi/services/storage/storage.dart';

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
    4: DownloadEpisode(
      1,
      '第01集',
      0,
      DownloadStatus.converting,
      0.99,
      325,
      325,
      '/downloads/playlist.m3u8',
      '/downloads',
      '',
      null,
      '',
      0,
      '/episode/1',
      storageSlot: 4,
    ),
  }, DateTime(2026));

  @override
  final recordKeys = ObservableList<String>()..add('source_7');

  @override
  void refreshRecords() {}

  @override
  DownloadRecord? getRecordSnapshot(String key) => record;

  @override
  (int, int)? getRemuxSegments(int bangumiId, String pluginName, int taskNumber) =>
      segments;

  @override
  double getSpeed(int bangumiId, String pluginName, int taskNumber) => 0;

  @override
  bool get supportsMp4Conversion => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pump(WidgetTester tester, _ConvertingDownloads downloads) async {
  tester.view.physicalSize = const Size(393, 852);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(home: DownloadPage(controller: downloads)),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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

  testWidgets('converting row separates the segment label from the count', (
    tester,
  ) async {
    await _pump(tester, _ConvertingDownloads((111, 325)));

    expect(tester.takeException(), isNull);
    expect(find.text('分片 · 111/325'), findsOneWidget);
    expect(find.text('转换完毕，正在删除分片'), findsNothing);
  });

  testWidgets('finished segments switch the detail to the cleanup notice', (
    tester,
  ) async {
    await _pump(tester, _ConvertingDownloads((325, 325)));

    expect(tester.takeException(), isNull);
    expect(find.text('转换完毕，正在删除分片'), findsOneWidget);
    expect(find.textContaining('分片 · '), findsNothing);
  });
}
