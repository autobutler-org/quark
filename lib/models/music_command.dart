/// What a photo frame asks this account's player to do (#4730).
enum MusicCommandAction {
  /// Play a paused track, pause a playing one.
  toggle,

  /// Move on to the next track in the play queue.
  next,
}

/// A photo frame's play/pause or next, from a `music_command` event on
/// `/api/v1/events`. The Quark sends it only to the sessions of the account
/// whose music the frame shows, and it names the track the frame showed, so
/// a player acts on it only while it plays that track ([isFor]).
class MusicCommand {
  /// A command to do [action] to the track at [relPath] on drive [serial],
  /// empty for the internal one.
  const MusicCommand({
    required this.action,
    required this.serial,
    required this.relPath,
  });

  /// Reads an event of [kind] carrying [data]. Null for any other event, and
  /// for a command this app does not know.
  static MusicCommand? fromEvent(String kind, Object? data) {
    if (kind != 'music_command' || data is! Map) return null;
    final action = switch (data['action']) {
      'toggle' => MusicCommandAction.toggle,
      'next' => MusicCommandAction.next,
      _ => null,
    };
    final relPath = data['relPath']?.toString() ?? '';
    if (action == null || relPath.isEmpty) return null;
    return MusicCommand(
      action: action,
      serial: data['serial']?.toString() ?? '',
      relPath: relPath,
    );
  }

  /// What to do.
  final MusicCommandAction action;

  /// The drive holding the track, empty for the internal one.
  final String serial;

  /// The track's path on its drive.
  final String relPath;

  /// Whether the command is for the track at [relPath] on drive [serial],
  /// empty for the internal one.
  bool isFor({required String serial, required String relPath}) =>
      this.serial == serial && _trim(this.relPath) == _trim(relPath);

  static String _trim(String path) =>
      path.startsWith('/') ? path.substring(1) : path;
}
