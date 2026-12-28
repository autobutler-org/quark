/// The file name of a voice memo recorded at [at] (#4930): the date and the
/// time to the second, `Voice memo 2026-12-16 14-05-09.m4a` for an [extension]
/// of `m4a`. Dashes stand in for the time's colons, which some drives refuse
/// in a name, and the order sorts memos by when they were made.
String voiceMemoName(DateTime at, String extension) =>
    _named('Voice memo', at, extension);

/// [voiceMemoName] for a chat voice message (#5837), which it is saved under
/// and which an app from before voice messages shows.
String voiceMessageName(DateTime at, String extension) =>
    _named('Voice message', at, extension);

String _named(String what, DateTime at, String extension) {
  String two(int n) => n.toString().padLeft(2, '0');
  final date = '${at.year}-${two(at.month)}-${two(at.day)}';
  final time = '${two(at.hour)}-${two(at.minute)}-${two(at.second)}';
  return '$what $date $time.$extension';
}
