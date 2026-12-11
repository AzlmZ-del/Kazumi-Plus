/// Airing information for a single episode.
class AiringSlot {
  const AiringSlot({
    required this.episode,
    required this.airTime,
  });

  final int episode;

  /// Airing time converted to the device's local time zone.
  final DateTime airTime;

  Map<String, dynamic> toJson() => {
        'episode': episode,
        'airingAt': airTime.millisecondsSinceEpoch ~/ 1000,
      };

  static AiringSlot? fromJson(Map<String, dynamic> json) {
    final episode = json['episode'];
    final airingAt = json['airingAt'];
    if (episode is! int || airingAt is! int) return null;
    return AiringSlot(
      episode: episode,
      // Interpret airingAt as UTC seconds before converting to local time.
      airTime: DateTime.fromMillisecondsSinceEpoch(airingAt * 1000, isUtc: true)
          .toLocal(),
    );
  }
}
