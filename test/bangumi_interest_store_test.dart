import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:kazumi/modules/bangumi/bangumi_interest.dart';
import 'package:kazumi/services/storage/bangumi_interest_store.dart';
import 'package:mobx/mobx.dart';
import 'package:path/path.dart' as p;

BangumiInterest _interest(int rate, {String comment = 'A review'}) =>
    BangumiInterest(
      id: 0,
      rate: rate,
      type: 2,
      comment: comment,
      tags: ['animation'],
      epStatus: 12,
      volStatus: 0,
      updatedAt: 1700000000,
    );

void main() {
  late Directory directory;
  late Box<Map> box;
  late BangumiInterestStore store;
  late bool enabled;
  final root = Directory(p.join('tmp', 'bangumi-interest-store-test')).absolute;

  setUp(() async {
    await root.create(recursive: true);
    directory = await root.createTemp('hive-');
    box = await Hive.openBox<Map>('interests', path: directory.path);
    enabled = true;
    store = BangumiInterestStore()..initialize(box, enabled: () => enabled);
  });

  tearDown(() async {
    if (box.isOpen) await box.close();
    expect(p.isWithin(root.path, directory.absolute.path), isTrue);
    await directory.delete(recursive: true);
  });

  test('persists review fields across reopening and supports deletion', () async {
    final interest = _interest(8);
    await store.begin(42).commit({42: interest});
    expect(store.get(42)?.toJson(), interest.toJson());
    expect(box.get(42), interest.toJson());

    await box.close();
    box = await Hive.openBox<Map>('interests', path: directory.path);
    store = BangumiInterestStore()..initialize(box);
    expect(store.get(42)?.toJson(), interest.toJson());

    await store.begin(42).commit({42: null});
    expect(store.get(42), isNull);
    expect(box.containsKey(42), isFalse);
  });

  test('notifies observers only when committed review data changes', () async {
    final values = <int?>[];
    final dispose = autorun((_) => values.add(store.get(42)?.rate));
    addTearDown(dispose.call);

    await store.begin(42).commit({42: _interest(8)});
    await store.begin(42).commit({42: _interest(8)});
    await store.begin(42).commit({42: _interest(9)});
    await store.begin(42).commit({42: null});

    expect(values, [null, 8, 9, null]);
  });

  test('an older request cannot replace or delete a newer submission', () async {
    final oldSingle = store.begin(42);
    final oldBatch = store.begin();
    await store.begin(42).commit({42: _interest(9, comment: 'New submission')});

    await oldSingle.commit({42: _interest(3)});
    await oldBatch.commit({42: null, 43: _interest(7)});

    expect(store.get(42)?.rate, 9);
    expect(store.get(42)?.comment, 'New submission');
    expect(store.get(43)?.rate, 7);
  });

  test('changing accounts clears reviews and invalidates old requests', () async {
    await store.setAccount('first');
    await store.begin(42).commit({42: _interest(8)});
    final session = store.session;
    final oldRequest = store.begin();
    final values = <int?>[];
    final dispose = autorun((_) => values.add(store.get(42)?.rate));
    addTearDown(dispose.call);
    var committed = false;

    await store.setAccount('second', commit: () async {
      expect(box.get('account'), {'username': 'second'});
      expect(store.get(42), isNull);
      committed = true;
    });
    await oldRequest.commit({42: _interest(4), 43: _interest(5)});

    expect(committed, isTrue);
    expect(session.isActive, isFalse);
    expect(store.session.isActive, isTrue);
    expect(store.get(42), isNull);
    expect(store.get(43), isNull);
    expect(box.keys, ['account']);
    expect(values, [8, null]);

    await store.begin(42).commit({42: _interest(10)});
    expect(store.get(42)?.rate, 10);
  });

  test('the same account preserves reviews and pending requests', () async {
    await store.setAccount('same');
    await store.begin(42).commit({42: _interest(8)});
    final session = store.session;
    final pending = store.begin(43);
    var commits = 0;

    await store.setAccount('same', commit: () async => commits++);
    await pending.commit({43: _interest(7)});

    expect(commits, 1);
    expect(store.session, same(session));
    expect(session.isActive, isTrue);
    expect(store.get(42)?.rate, 8);
    expect(store.get(43)?.rate, 7);
  });

  test('clear immediately invalidates old sessions and allows new writes', () async {
    await store.setAccount('first');
    await store.begin(42).commit({42: _interest(8)});
    final session = store.session;
    final oldRequest = store.begin();
    final values = <int?>[];
    final dispose = autorun((_) => values.add(store.get(42)?.rate));
    addTearDown(dispose.call);

    final clearing = store.clear();
    expect(session.isActive, isFalse);
    await clearing;
    await oldRequest.commit({42: _interest(4), 43: _interest(5)});

    expect(box.isEmpty, isTrue);
    expect(store.get(42), isNull);
    expect(store.get(43), isNull);
    expect(store.session.isActive, isTrue);
    expect(values, [8, null]);

    await store.begin(42).commit({42: _interest(9)});
    expect(store.get(42)?.rate, 9);
  });

  test('disabled storage hides reviews and rejects commits', () async {
    await store.begin(42).commit({42: _interest(8)});
    final pending = store.begin();
    enabled = false;

    expect(store.enabled, isFalse);
    expect(store.get(42), isNull);
    await pending.commit({42: _interest(3), 43: _interest(7)});
    await store.begin(42).commit({42: null});
    expect(box.get(42)?['rate'], 8);
    expect(box.containsKey(43), isFalse);

    enabled = true;
    expect(store.get(42)?.rate, 8);
    expect(store.get(43), isNull);
  });
}
