String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
}

String formatSpeed(double bytesPerSec) {
  // Narrow rows break after the "/" of the unit, so bind the number, the unit
  // and the trailing "s" into one unbreakable run.
  const join = '\u2060';
  final value = bytesPerSec < 1024
      ? bytesPerSec.toStringAsFixed(0)
      : bytesPerSec < 1024 * 1024
      ? (bytesPerSec / 1024).toStringAsFixed(1)
      : (bytesPerSec / 1024 / 1024).toStringAsFixed(1);
  final unit = bytesPerSec < 1024
      ? 'B'
      : bytesPerSec < 1024 * 1024
      ? 'KB'
      : 'MB';
  return '$value$join$unit/$join'
      's';
}

String durationToString(Duration duration) {
  String pad(int n) => n.toString().padLeft(2, '0');
  final hours = pad(duration.inHours % 24);
  final minutes = pad(duration.inMinutes % 60);
  final seconds = pad(duration.inSeconds % 60);
  if (hours == '00') {
    return '$minutes:$seconds';
  }
  return '$hours:$minutes:$seconds';
}
