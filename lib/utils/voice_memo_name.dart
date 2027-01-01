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

/// The file name of voice messages sent from [first] to [last], joined into
/// one file (#5839): `Voice messages 2026-12-12 to 2026-12-14.m4a`, or `.wav`
/// when [extension] is `wav`, with the one date when they are from one day.
String voiceMessagesName(
  DateTime first,
  DateTime last, [
  String extension = 'm4a',
]) {
  final from = _date(first);
  final to = _date(last);
  return 'Voice messages ${from == to ? from : '$from to $to'}.$extension';
}

String _named(String what, DateTime at, String extension) {
  final time = '${_two(at.hour)}-${_two(at.minute)}-${_two(at.second)}';
  return '$what ${_date(at)} $time.$extension';
}

String _date(DateTime at) => '${at.year}-${_two(at.month)}-${_two(at.day)}';

String _two(int n) => n.toString().padLeft(2, '0');
