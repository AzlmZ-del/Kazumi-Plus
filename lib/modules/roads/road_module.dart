/// A playback road: a group of episode sources for the same anime.
///
/// [data] and [identifier] are parallel arrays and must have the same length
/// with matching indices. [data] stores each episode's locator: an episode
/// number string for online playback or a video URL for offline downloads,
/// whose exact meaning is interpreted by the caller for the scenario.
/// [identifier] is the human-readable episode name.
class Road {
  String name;
  List<String> data;
  List<String> identifier;
  List<Map<String, Object?>> episodeVariables;

  Road({
    required this.name,
    required this.data,
    required this.identifier,
    List<Map<String, Object?>>? episodeVariables,
  }) : episodeVariables = episodeVariables ?? <Map<String, Object?>>[];
}
