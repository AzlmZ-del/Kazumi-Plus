import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/anime_schedule/airing_schedule_service.dart';

void main() {
  test('overlapping requests join only the required chunk', () async {
    final firstChunk = Completer<int>();
    final secondChunk = Completer<int>();
    final secondStarted = Completer<void>();
    final calls = <List<int>>[];
    final service = AiringScheduleService.inMemory(
      fetchChunk: (ids) {
        calls.add(List.of(ids));
        if (calls.length == 1) return firstChunk.future;
        secondStarted.complete();
        return secondChunk.future;
      },
    );

    var allDone = false;
    final all = service
        .fetch(List.generate(51, (index) => index + 1))
        .then((_) => allDone = true);
    var joinedDone = false;
    final joined = service.fetch([1]).then((_) => joinedDone = true);
    await Future<void>.delayed(Duration.zero);
    expect(joinedDone, isFalse);
    expect(calls, hasLength(1));

    firstChunk.complete(0);
    await secondStarted.future;
    await joined;
    expect(joinedDone, isTrue);
    expect(allDone, isFalse);
    expect(calls.last, [51]);
    secondChunk.complete(0);
    await all;
  });

  test('finishing an older batch cannot release a newer retry', () async {
    final responses = List.generate(3, (_) => Completer<int>());
    final startedSecond = Completer<void>();
    var calls = 0;
    final service = AiringScheduleService.inMemory(
      fetchChunk: (ids) {
        final index = calls++;
        if (index == 1) startedSecond.complete();
        return responses[index].future;
      },
    );
    final first = service.fetch(List.generate(51, (index) => index + 1));
    responses[0].complete(0);
    await startedSecond.future;
    final retry = service.fetch([1]);
    var waiterDone = false;
    final waiter = service.fetch([1]).then((_) => waiterDone = true);
    expect(calls, 3);

    responses[1].complete(0);
    await first;
    await Future<void>.delayed(Duration.zero);
    expect(waiterDone, isFalse);
    responses[2].complete(0);
    await Future.wait([retry, waiter]);
    expect(waiterDone, isTrue);
  });

  test('failed requests release their IDs for a later retry', () async {
    var calls = 0;
    final service = AiringScheduleService.inMemory(
      fetchChunk: (_) async {
        if (calls++ == 0) throw StateError('failed');
        return 1;
      },
    );
    await expectLater(service.fetch([1]), throwsStateError);
    expect(await service.fetch([1]), 1);
    expect(calls, 2);
  });
}
