import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/modules/bangumi/bangumi_collection.dart';
import 'package:kazumi/modules/bangumi/bangumi_collection_type.dart';
import 'package:kazumi/modules/bangumi/bangumi_item.dart';
import 'package:kazumi/modules/bangumi/sync_priority.dart';
import 'package:kazumi/modules/bangumi/bangumi_tag.dart';
import 'package:kazumi/modules/collect/collect_change_module.dart';
import 'package:kazumi/modules/collect/collect_module.dart';
import 'package:kazumi/modules/collect/collect_sync_merger.dart';
import 'package:kazumi/modules/collect/collect_sync_plan.dart';
import 'package:kazumi/modules/collect/collect_type.dart';

void main() {
  group('CollectSyncPlan', () {
    test('keeps WebDAV history-only mode out of collectible sync', () {
      const plan = CollectSyncPlan(
        webDavEnabled: true,
        webDavCollectiblesEnabled: false,
        bangumiEnabled: false,
      );

      expect(plan.shouldSyncWebDavCollectibles, isFalse);
      expect(plan.shouldSyncBangumi, isFalse);
      expect(plan.canSync, isFalse);
    });

    test('allows Bangumi-only sync while WebDAV is enabled for history', () {
      const plan = CollectSyncPlan(
        webDavEnabled: true,
        webDavCollectiblesEnabled: false,
        bangumiEnabled: true,
      );

      expect(plan.shouldSyncWebDavCollectibles, isFalse);
      expect(plan.shouldSyncBangumi, isTrue);
      expect(plan.canSync, isTrue);
    });

    test('allows WebDAV-only collectible sync', () {
      const plan = CollectSyncPlan(
        webDavEnabled: true,
        webDavCollectiblesEnabled: true,
        bangumiEnabled: false,
      );

      expect(plan.shouldSyncWebDavCollectibles, isTrue);
      expect(plan.shouldSyncBangumi, isFalse);
      expect(plan.canSync, isTrue);
    });

    test('uploads back to WebDAV only after both sources finished', () {
      const plan = CollectSyncPlan(
        webDavEnabled: true,
        webDavCollectiblesEnabled: true,
        bangumiEnabled: true,
      );

      expect(
        plan.shouldUploadWebDavAfterBangumi(
          webDavSynced: true,
          bangumiSynced: true,
        ),
        isTrue,
      );
      expect(
        plan.shouldUploadWebDavAfterBangumi(
          webDavSynced: true,
          bangumiSynced: false,
        ),
        isFalse,
      );
    });
  });

  group('CollectSyncMerger', () {
    test('merges local change log into WebDAV collectibles', () {
      final mergeResult = CollectSyncMerger.mergeWebDav(
        localCollectibles: [
          _collect(1, CollectType.watching, 10),
          _collect(2, CollectType.watched, 20),
          _collect(3, CollectType.abandoned, 30),
        ],
        localChanges: [
          _change(10, 1, 1, CollectType.watching, 10),
          _change(11, 2, 2, CollectType.watched, 20),
          _change(12, 3, 3, CollectType.abandoned, 30),
        ],
        remoteCollectibles: [
          _collect(2, CollectType.planToWatch, 5),
          _collect(3, CollectType.watching, 5),
          _collect(4, CollectType.onHold, 5),
        ],
        remoteChanges: [
          _change(9, 4, 1, CollectType.onHold, 5),
        ],
      );

      expect(_typesById(mergeResult.collectibles), {
        1: CollectType.watching.value,
        2: CollectType.watched.value,
        4: CollectType.onHold.value,
      });
      expect(mergeResult.changes.map((change) => change.id), [9, 10, 11, 12]);
    });

    test('same legacy ID does not discard an unrelated local addition', () {
      final merged = CollectSyncMerger.mergeWebDav(
        localCollectibles: [_collect(1, CollectType.watching, 10)],
        localChanges: [_change(10, 1, 1, CollectType.watching, 10)],
        remoteCollectibles: [_collect(2, CollectType.watched, 10)],
        remoteChanges: [_change(10, 2, 1, CollectType.watched, 10)],
      );
      expect(_typesById(merged.collectibles).keys, unorderedEquals([1, 2]));
      expect(merged.changes, hasLength(2));
    });

    test('same legacy ID does not discard an unrelated local deletion', () {
      final merged = CollectSyncMerger.mergeWebDav(
        localCollectibles: const [],
        localChanges: [_change(10, 1, 3, CollectType.watching, 10)],
        remoteCollectibles: [
          _collect(1, CollectType.watching, 5),
          _collect(2, CollectType.watched, 10),
        ],
        remoteChanges: [_change(10, 2, 1, CollectType.watched, 10)],
      );
      expect(_typesById(merged.collectibles).keys, [2]);
      expect(merged.changes, hasLength(2));
    });

    test('new event identities survive equal numeric IDs', () {
      final a = CollectedBangumiChange(10, 1, 1, 1, 10, eventId: 'a');
      final b = CollectedBangumiChange(10, 2, 1, 1, 10, eventId: 'b');
      final first = CollectSyncMerger.mergeWebDav(
        localCollectibles: [_collect(1, CollectType.watching, 10)], localChanges: [a],
        remoteCollectibles: [_collect(2, CollectType.watching, 10)], remoteChanges: [b]);
      final repeated = CollectSyncMerger.mergeWebDav(
        localCollectibles: first.collectibles, localChanges: first.changes,
        remoteCollectibles: first.collectibles, remoteChanges: first.changes);
      expect(_typesById(first.collectibles).keys, unorderedEquals([1, 2]));
      expect(repeated.changes.map((c) => c.syncKey), ['event:a', 'event:b']);
    });

    for (final side in ['local', 'remote', 'both']) {
      test('same event identity with different payload fails: $side', () {
        final a = CollectedBangumiChange(10, 1, 1, 1, 10, eventId: 'same');
        final b = CollectedBangumiChange(10, 2, 3, 1, 10, eventId: 'same');
        expect(() => CollectSyncMerger.mergeWebDav(
          localCollectibles: const [], remoteCollectibles: const [],
          localChanges: side == 'local' ? [a, b] : side == 'both' ? [a] : [],
          remoteChanges: side == 'remote' ? [a, b] : side == 'both' ? [b] : []),
          throwsFormatException);
      });
    }

    test('same-second local sequence wins over random identity order', () {
      final deleted = CollectedBangumiChange(10, 1, 3, 1, 10, eventId: 'z');
      final added = CollectedBangumiChange(11, 1, 1, 1, 10, eventId: 'a');
      final merged = CollectSyncMerger.mergeWebDav(
        localCollectibles: [_collect(1, CollectType.watching, 10)],
        localChanges: [added, deleted], remoteCollectibles: const [], remoteChanges: const []);
      expect(_typesById(merged.collectibles), {1: CollectType.watching.value});
      expect(merged.changes.map((c) => c.id), [10, 11]);
    });

    test('legacy collisions on one subject converge in both directions', () {
      final added = _change(10, 1, 1, CollectType.watching, 10);
      final deleted = _change(10, 1, 3, CollectType.watching, 10);
      for (final reverse in [false, true]) {
        final merged = CollectSyncMerger.mergeWebDav(
          localCollectibles: reverse ? const [] : [_collect(1, CollectType.watching, 10)],
          localChanges: [reverse ? deleted : added],
          remoteCollectibles: reverse ? [_collect(1, CollectType.watching, 10)] : const [],
          remoteChanges: [reverse ? added : deleted]);
        expect(merged.collectibles, isEmpty);
        expect(merged.changes, hasLength(2));
      }
    });

    test('newer remote deletion blocks stale local addition without losing log', () {
      final stale = _change(10, 1, 1, CollectType.watching, 10);
      final deletion = _change(11, 1, 3, CollectType.watching, 20);
      final merged = CollectSyncMerger.mergeWebDav(
        localCollectibles: [_collect(1, CollectType.watching, 10)], localChanges: [stale],
        remoteCollectibles: const [], remoteChanges: [deletion]);
      expect(merged.collectibles, isEmpty);
      expect(merged.changes, hasLength(2));
    });

    test('newer update after deletion converges in both directions', () {
      final deletion = _change(10, 1, 3, CollectType.watching, 10);
      final update = _change(11, 1, 2, CollectType.watched, 20);
      for (final reverse in [false, true]) {
        final merged = CollectSyncMerger.mergeWebDav(
          localCollectibles: reverse ? const [] : [_collect(1, CollectType.watched, 20)],
          localChanges: [reverse ? deletion : update],
          remoteCollectibles: reverse ? [_collect(1, CollectType.watched, 20)] : const [],
          remoteChanges: [reverse ? update : deletion]);
        expect(_typesById(merged.collectibles), {1: CollectType.watched.value});
      }
    });

    test('shared legacy log is not replayed or assigned a new identity', () {
      final old = _change(10, 1, 1, CollectType.watching, 10);
      final merged = CollectSyncMerger.mergeWebDav(
        localCollectibles: [_collect(1, CollectType.watching, 10)], localChanges: [old, old],
        remoteCollectibles: const [], remoteChanges: [old]);
      expect(merged.collectibles, isEmpty);
      expect(merged.changes.single.eventId, isNull);
      expect(merged.changes.single.syncKey, old.syncKey);
    });

    test('plans Bangumi changes after local and WebDAV already diverged', () {
      final webDavResult = CollectSyncMerger.mergeWebDav(
        localCollectibles: [
          _collect(1, CollectType.watching, 10),
        ],
        localChanges: [
          _change(10, 1, 1, CollectType.watching, 10),
        ],
        remoteCollectibles: [
          _collect(2, CollectType.watched, 5),
          _collect(4, CollectType.onHold, 5),
        ],
        remoteChanges: [
          _change(9, 2, 1, CollectType.watched, 5),
          _change(8, 4, 1, CollectType.onHold, 5),
        ],
      );

      final bangumiPlan = CollectSyncMerger.planBangumi(
        localCollectibles: webDavResult.collectibles,
        remoteCollections: [
          _remote(1, BangumiCollectionType.watched, 40),
          _remote(2, BangumiCollectionType.watched, 20),
          _remote(3, BangumiCollectionType.onHold, 30),
        ],
        priority: BangumiSyncPriority.bangumiFirst,
      );

      expect(bangumiPlan.totalOperations, 3);
      expect(
        bangumiPlan.localOnlyUploads.map((upload) => upload.bangumiId),
        [4],
      );
      expect(
          bangumiPlan.localOnlyUploads.single.type, CollectType.onHold.value);
      expect(
        bangumiPlan.remoteOnlyPuts.map(
          (mutation) => mutation.collectible.bangumiItem.id,
        ),
        [3],
      );
      expect(
        bangumiPlan.conflictLocalUpdates.map(
          (mutation) => mutation.collectible.bangumiItem.id,
        ),
        [1],
      );
      expect(
        bangumiPlan.conflictLocalUpdates.single.collectible.type,
        CollectType.watched.value,
      );
      expect(bangumiPlan.conflictUploads, isEmpty);
    });

    test('uses local priority and skips unsupported Bangumi collection types',
        () {
      final plan = CollectSyncMerger.planBangumi(
        localCollectibles: [
          _collect(1, CollectType.watching, 10),
        ],
        remoteCollections: [
          _remote(1, BangumiCollectionType.watched, 40),
          _remote(2, BangumiCollectionType.unknown, 50),
        ],
        priority: BangumiSyncPriority.localFirst,
      );

      expect(plan.totalOperations, 1);
      expect(plan.conflictUploads.single.bangumiId, 1);
      expect(plan.conflictUploads.single.type, CollectType.watching.value);
      expect(plan.remoteOnlyPuts, isEmpty);
      expect(plan.conflictLocalUpdates, isEmpty);
    });

    test('resolves conflicts with timeFirst (local newer, remote newer, same moment)', () {
      final plan = CollectSyncMerger.planBangumi(
        localCollectibles: [
          // id 1: local newer (timestamp 50 vs remote 10)
          _collect(1, CollectType.watching, 50),
          // id 2: remote newer (timestamp 10 vs remote 50)
          _collect(2, CollectType.planToWatch, 10),
          // id 3: same moment (timestamp 30 vs remote 30) -> default to local (conflictUploads)
          _collect(3, CollectType.onHold, 30),
          // id 4: local only
          _collect(4, CollectType.watched, 20),
        ],
        remoteCollections: [
          _remote(1, BangumiCollectionType.watched, 10),
          _remote(2, BangumiCollectionType.watched, 50),
          _remote(3, BangumiCollectionType.abandoned, 30),
          // id 5: remote only
          _remote(5, BangumiCollectionType.planToWatch, 40),
        ],
        priority: BangumiSyncPriority.timeFirst,
      );

      expect(plan.totalOperations, 5);
      // local only upload
      expect(plan.localOnlyUploads.map((u) => u.bangumiId), [4]);
      expect(plan.localOnlyUploads.single.type, CollectType.watched.value);
      // remote only put
      expect(plan.remoteOnlyPuts.map((p) => p.collectible.bangumiItem.id), [5]);
      expect(plan.remoteOnlyPuts.single.collectible.type, CollectType.planToWatch.value);
      // conflict uploads: id 1 (local newer), id 3 (same moment)
      expect(plan.conflictUploads.map((u) => u.bangumiId), [1, 3]);
      expect(plan.conflictUploads.firstWhere((u) => u.bangumiId == 1).type, CollectType.watching.value);
      expect(plan.conflictUploads.firstWhere((u) => u.bangumiId == 3).type, CollectType.onHold.value);
      // conflict local updates: id 2 (remote newer)
      expect(plan.conflictLocalUpdates.map((u) => u.collectible.bangumiItem.id), [2]);
      expect(plan.conflictLocalUpdates.single.collectible.type, CollectType.watched.value);
    });

    test('webCalendarDays compares UTC+8 calendar day and favors local on the same day', () {
      // UTC+8: local Jan 2 04:00, web Jan 2 08:00.
      // The web instant is later, but the same calendar day favors local.
      final local = _collectAt(1, CollectType.watching, DateTime.utc(2026, 1, 1, 20, 0));
      final remote = _remoteAt(1, BangumiCollectionType.watched, DateTime.utc(2026, 1, 2, 0, 0));

      final webPlan = CollectSyncMerger.planBangumi(
        localCollectibles: [local],
        remoteCollections: [remote],
        priority: BangumiSyncPriority.timeFirst,
        webCalendarDays: true,
      );
      expect(webPlan.conflictUploads.map((u) => u.bangumiId), [1]);
      expect(webPlan.conflictLocalUpdates, isEmpty);

      // Without webCalendarDays, the later web instant updates local state.
      final instantPlan = CollectSyncMerger.planBangumi(
        localCollectibles: [local],
        remoteCollections: [remote],
        priority: BangumiSyncPriority.timeFirst,
      );
      expect(instantPlan.conflictLocalUpdates.map((u) => u.collectible.bangumiItem.id), [1]);
      expect(instantPlan.conflictUploads, isEmpty);
    });

    test('webCalendarDays decides by calendar day when local is strictly earlier or later', () {
      // UTC+8: local Jan 1 18:00, web Jan 2 04:00; the web date wins.
      final olderLocal = _collectAt(1, CollectType.watching, DateTime.utc(2026, 1, 1, 10, 0));
      final newerRemote = _remoteAt(1, BangumiCollectionType.watched, DateTime.utc(2026, 1, 1, 20, 0));
      // UTC+8: local Jan 3 09:00, web Jan 2 23:59; the local date wins.
      final newerLocal = _collectAt(2, CollectType.watched, DateTime.utc(2026, 1, 3, 1, 0));
      final olderRemote = _remoteAt(2, BangumiCollectionType.watching, DateTime.utc(2026, 1, 2, 15, 59));

      final plan = CollectSyncMerger.planBangumi(
        localCollectibles: [olderLocal, newerLocal],
        remoteCollections: [newerRemote, olderRemote],
        priority: BangumiSyncPriority.timeFirst,
        webCalendarDays: true,
      );

      expect(plan.conflictUploads.map((u) => u.bangumiId), [2]);
      expect(plan.conflictLocalUpdates.map((u) => u.collectible.bangumiItem.id), [1]);
    });

    test('webCalendarDays is ignored when priority is not timeFirst', () {
      final local = _collectAt(1, CollectType.watching, DateTime.utc(2026, 1, 1, 20, 0));
      final remote = _remoteAt(1, BangumiCollectionType.watched, DateTime.utc(2026, 1, 2, 0, 0));

      final localFirst = CollectSyncMerger.planBangumi(
        localCollectibles: [local],
        remoteCollections: [remote],
        priority: BangumiSyncPriority.localFirst,
        webCalendarDays: true,
      );
      expect(localFirst.conflictUploads.map((u) => u.bangumiId), [1]);

      final bangumiFirst = CollectSyncMerger.planBangumi(
        localCollectibles: [local],
        remoteCollections: [remote],
        priority: BangumiSyncPriority.bangumiFirst,
        webCalendarDays: true,
      );
      expect(bangumiFirst.conflictLocalUpdates.map((u) => u.collectible.bangumiItem.id), [1]);
    });

    test('web conflict local update keeps local bangumiItem detail metadata', () {
      final localItem = _item(1)
        ..nameCn = '本机中文名'
        ..summary = '本机简介';
      final local = CollectedBangumi(
        localItem,
        DateTime.utc(2026, 1, 1, 10, 0),
        CollectType.watching.value,
      );
      final remote = _remoteAt(1, BangumiCollectionType.watched, DateTime.utc(2026, 1, 1, 20, 0));

      final plan = CollectSyncMerger.planBangumi(
        localCollectibles: [local],
        remoteCollections: [remote],
        priority: BangumiSyncPriority.timeFirst,
        webCalendarDays: true,
      );

      final updated = plan.conflictLocalUpdates.single.collectible;
      expect(updated.bangumiItem.nameCn, '本机中文名');
      expect(updated.bangumiItem.summary, '本机简介');
      expect(updated.type, CollectType.watched.value);
      expect(updated.time, DateTime.utc(2026, 1, 1, 20, 0));
    });
  });

  group('BangumiSyncPriority', () {
    test('fromValue maps correctly including timeFirst and fallback', () {
      expect(BangumiSyncPriority.fromValue(0), BangumiSyncPriority.localFirst);
      expect(BangumiSyncPriority.fromValue(1), BangumiSyncPriority.bangumiFirst);
      expect(BangumiSyncPriority.fromValue(2), BangumiSyncPriority.timeFirst);
      expect(BangumiSyncPriority.fromValue(999), BangumiSyncPriority.localFirst);
      expect(BangumiSyncPriority.timeFirst.value, 2);
      expect(BangumiSyncPriority.timeFirst.label, '最新优先');
    });
  });

  group('BangumiCollection.fromJson', () {
    test('parses normal JSON correctly', () {
      final collection = BangumiCollection.fromJson({
        'updated_at': '2026-08-30T14:00:00Z',
        'type': 2,
        'subject': {
          'id': 12345,
          'date': '2026-04-01',
          'name': 'Original Name',
          'name_cn': '中文名',
          'short_summary': '这是一部动画',
          'score': 8.5,
          'eps': 24,
          'rank': 42,
          'images': {
            'large': 'https://example.com/large.jpg',
          },
          'tags': [
            {'name': '科幻', 'count': 100},
          ],
        },
      });

      expect(collection.bangumiId, 12345);
      expect(collection.name, 'Original Name');
      expect(collection.nameCn, '中文名');
      expect(collection.shortSummary, '这是一部动画');
      expect(collection.score, 8.5);
      expect(collection.rank, 42);
      expect(collection.type, BangumiCollectionType.watched);
      expect(collection.updatedAt, DateTime.parse('2026-08-30T14:00:00Z'));
      expect(collection.images['large'], 'https://example.com/large.jpg');
      expect(collection.tags.length, 1);
    });

    test('handles missing or malformed fields defensively while requiring valid updated_at', () {
      final collection = BangumiCollection.fromJson({
        'updated_at': '2026-08-30T14:00:00Z',
        'type': 1,
        'subject': {
          'id': 999,
          'score': 7, // integer instead of double
          // missing short_summary, eps, rank, images, tags
        },
      });

      expect(collection.bangumiId, 999);
      expect(collection.score, 7.0);
      expect(collection.shortSummary, '');
      expect(collection.rank, 0);
      expect(collection.updatedAt, DateTime.parse('2026-08-30T14:00:00Z'));
      expect(collection.images['large'], '');
      expect(collection.tags, isEmpty);
    });

    test('throws FormatException on missing, empty, or invalid updated_at', () {
      expect(
        () => BangumiCollection.fromJson({
          'type': 1,
          'subject': {'id': 999},
        }),
        throwsA(isA<FormatException>()),
      );

      expect(
        () => BangumiCollection.fromJson({
          'updated_at': '',
          'type': 1,
          'subject': {'id': 999},
        }),
        throwsA(isA<FormatException>()),
      );

      expect(
        () => BangumiCollection.fromJson({
          'updated_at': 'invalid-date-string',
          'type': 1,
          'subject': {'id': 999},
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('falls back to subject_id when subject.id is missing', () {
      final collection = BangumiCollection.fromJson({
        'updated_at': '2026-08-30T14:00:00Z',
        'subject_id': 888,
        'type': 1,
        'subject': {
          'name': 'Fallback Name',
        },
      });
      expect(collection.bangumiId, 888);
      expect(collection.name, 'Fallback Name');
    });

    test('throws FormatException when subject id is missing or invalid', () {
      expect(
        () => BangumiCollection.fromJson({
          'type': 1,
          'subject': {
            'name': 'No ID',
          },
        }),
        throwsA(isA<FormatException>()),
      );

      expect(
        () => BangumiCollection.fromJson({
          'subject_id': 0,
          'type': 1,
          'subject': {
            'id': 0,
            'name': 'Zero ID',
          },
        }),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

CollectedBangumi _collect(int id, CollectType type, int timestamp) {
  return CollectedBangumi(
    _item(id),
    DateTime.fromMillisecondsSinceEpoch(timestamp * 1000),
    type.value,
  );
}

CollectedBangumi _collectAt(int id, CollectType type, DateTime time) {
  return CollectedBangumi(_item(id), time, type.value);
}

BangumiCollection _remoteAt(
  int id,
  BangumiCollectionType type,
  DateTime time,
) {
  return BangumiCollection(
    id,
    '2026-01-01',
    time,
    type,
    'subject $id',
    '条目 $id',
    '',
    0,
    0,
    const {
      'large': '',
      'common': '',
      'medium': '',
      'small': '',
      'grid': '',
    },
    const [],
  );
}

CollectedBangumiChange _change(
  int id,
  int bangumiId,
  int action,
  CollectType type,
  int timestamp,
) {
  return CollectedBangumiChange(
    id,
    bangumiId,
    action,
    type.value,
    timestamp,
  );
}

BangumiCollection _remote(
  int id,
  BangumiCollectionType type,
  int timestamp,
) {
  return BangumiCollection(
    id,
    '2026-01-01',
    DateTime.fromMillisecondsSinceEpoch(timestamp * 1000),
    type,
    'subject $id',
    '条目 $id',
    '',
    0,
    0,
    const {
      'large': '',
      'common': '',
      'medium': '',
      'small': '',
      'grid': '',
    },
    const [],
  );
}

BangumiItem _item(int id) {
  return BangumiItem(
    id: id,
    type: 2,
    name: 'subject $id',
    nameCn: '条目 $id',
    summary: '',
    airDate: '2026-01-01',
    airWeekday: 4,
    rank: 0,
    images: const {
      'large': '',
      'common': '',
      'medium': '',
      'small': '',
      'grid': '',
    },
    tags: const <BangumiTag>[],
    alias: const [],
    ratingScore: 0,
    votes: 0,
    votesCount: const [],
    info: '',
  );
}

Map<int, int> _typesById(List<CollectedBangumi> collectibles) {
  return {
    for (final collectible in collectibles)
      collectible.bangumiItem.id: collectible.type,
  };
}
