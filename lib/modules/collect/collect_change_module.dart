import 'dart:math';

import 'package:hive_ce/hive.dart';

part 'collect_change_module.g.dart';

// The box stores the changes history of collected bangumi
// The changes will be used to sync with webDav
@HiveType(typeId: 5)
class CollectedBangumiChange {
  // Legacy numeric sequence; syncKey provides the storage and sync identity.
  @HiveField(0)
  int id;

  @HiveField(1)
  int bangumiID;

  // 1. add
  // 2. update
  // 3. delete
  @HiveField(2)
  int action;

  // 1 = watching, 2 = planned, 3 = on hold, 4 = watched, 5 = dropped.
  // Values differ from the API BangumiCollectionType; convert with toCollectType().
  @HiveField(3)
  int type;

  @HiveField(4)
  int timestamp;

  @HiveField(5)
  final String? eventId;

  CollectedBangumiChange(
    this.id,
    this.bangumiID,
    this.action,
    this.type,
    this.timestamp, {
    this.eventId,
  });

  static String generateEventId() {
    final random = Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  // Legacy events have no device identity; retain distinct payloads on ID collision.
  String get syncKey => eventId == null
      ? 'legacy:$id:$bangumiID:$action:$type:$timestamp'
      : 'event:$eventId';

  bool hasSamePayload(CollectedBangumiChange other) =>
      id == other.id &&
      bangumiID == other.bangumiID &&
      action == other.action &&
      type == other.type &&
      timestamp == other.timestamp;

  static int compare(CollectedBangumiChange a, CollectedBangumiChange b) {
    final time = a.timestamp.compareTo(b.timestamp);
    if (time != 0) return time;
    final sequence = a.id.compareTo(b.id);
    return sequence != 0 ? sequence : a.syncKey.compareTo(b.syncKey);
  }

  @override
  String toString() {
    return 'id: $id, bangumi: $bangumiID, action: $action, time: $timestamp';
  }
}
