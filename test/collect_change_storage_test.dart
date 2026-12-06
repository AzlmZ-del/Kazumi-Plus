import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/hive_registrar.g.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/collect/collect_change_module.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/services/storage/storage.dart';

class _LegacyAdapter extends CollectedBangumiChangeAdapter {
  @override
  void write(BinaryWriter writer, CollectedBangumiChange obj) {
    writer
      ..writeByte(5)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.bangumiID)
      ..writeByte(2)
      ..write(obj.action)
      ..writeByte(3)
      ..write(obj.type)
      ..writeByte(4)
      ..write(obj.timestamp);
  }
}

void main() {
  test(
    'legacy Hive data, colliding events and new identities survive reopening',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'collect-event-storage-',
      );
      Hive.init(dir.path);
      Hive.registerAdapters();
      try {
        Hive.registerAdapter(_LegacyAdapter(), override: true);
        var box = await Hive.openBox<CollectedBangumiChange>('collectchanges');
        final id = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 100000;
        await box.put(id, CollectedBangumiChange(id, 1, 3, 1, 10));
        await box.close();
        Hive.registerAdapter(CollectedBangumiChangeAdapter(), override: true);
        box = await Hive.openBox<CollectedBangumiChange>('collectchanges');
        expect(box.values.single.eventId, isNull);
        GStorage.collectChanges = box;
        GStorage.collectibles = await Hive.openBox<CollectedBangumi>(
          'collectibles',
        );
        final remote = CollectedBangumiChange(id, 2, 3, 1, 10);
        await GStorage.patchCollectibles([], [remote]);
        expect(box.length, 2);
        expect(box.keys.every((key) => key is String), isTrue);
        final batch = await Future.wait(
          List.generate(
            20,
            (i) => GStorage.appendCollectChange(
              bangumiId: i + 3,
              action: 3,
              type: 1,
              timestamp: 10,
            ),
          ),
        );
        expect(batch.map((change) => change.eventId).toSet(), hasLength(20));
        expect(batch.every((change) => change.id > id), isTrue);
        expect(batch.map((change) => change.id).toSet(), hasLength(20));
        final keys = box.values.map((change) => change.syncKey).toSet();
        await box.close();
        box = await Hive.openBox<CollectedBangumiChange>('collectchanges');
        GStorage.collectChanges = box;
        expect(box.values.map((change) => change.syncKey).toSet(), keys);
        await GStorage.patchCollectibles([], box.values.toList());
        expect(box.length, 22);
        final newest = await GStorage.appendCollectChange(
          bangumiId: 100,
          action: 3,
          type: 1,
        );
        expect(newest.id, greaterThan(batch.last.id));
        final item = BangumiItem(
          id: 500,
          type: 2,
          name: 'fixture',
          nameCn: '',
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
        await GStorage.putCollectible(
          CollectedBangumi(item, DateTime(2026), 1),
        );
        final before = box.values.map((change) => change.syncKey).toList();
        await expectLater(
          GStorage.patchCollectibles([], [
            CollectedBangumiChange(
              newest.id,
              999,
              3,
              1,
              newest.timestamp,
              eventId: newest.eventId,
            ),
          ]),
          throwsFormatException,
        );
        expect(box.values.map((change) => change.syncKey).toList(), before);
        expect(GStorage.collectibles.values.single.bangumiItem.id, 500);
      } finally {
        await Hive.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test('independent new event IDs are fixed-size random identities', () {
    final ids = List.generate(
      1000,
      (_) => CollectedBangumiChange.generateEventId(),
    );
    expect(ids.toSet(), hasLength(1000));
    expect(ids.every((id) => RegExp(r'^[0-9a-f]{32}$').hasMatch(id)), isTrue);
  });
}
