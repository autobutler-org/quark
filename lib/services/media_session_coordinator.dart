import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/media_session.dart';

/// Shares the system's one now-playing session between the things that play
/// (#5429): the music player and a book being read aloud.
///
/// The system has one set of media controls and, in the native builds,
/// `audio_service` takes one handler for the life of the app. Each player
/// [join]s and gets a [MediaSession] of its own to report to. The coordinator
/// passes on the reports of one of them, the holder, and binds the system's
/// controls to the holder's actions:
///
/// - With no holder, the first to report holds the controls.
/// - Another member takes them when it starts playing, going from paused or
///   nothing to playing. A member that merely goes on reporting does not, so
///   a last tick from the player being paused cannot take them back.
/// - When the holder clears its session the controls go back to another
///   member that still has something loaded, shown as it last reported, and
///   the system is cleared when there is none.
class MediaSessionCoordinator {
  /// Shares [system], the platform's session.
  MediaSessionCoordinator(MediaSession system) : _system = system;

  /// The app's coordinator, over the platform's session.
  static final instance = MediaSessionCoordinator(MediaSession());

  final MediaSession _system;

  /// The members with something loaded, the holder among them.
  final _loaded = <_SharedMediaSession>[];
  _SharedMediaSession? _holder;

  /// A session for one player to bind and report to as if it were alone.
  MediaSession join() => _SharedMediaSession(this);

  void _bound(_SharedMediaSession member) {
    if (identical(member, _holder)) _system.bind(member.actions!);
  }

  void _reported(_SharedMediaSession member, _MediaSessionReport report) {
    final started = report.playing && !(member.last?.playing ?? false);
    member.last = report;
    if (!_loaded.contains(member)) _loaded.add(member);
    if (!identical(member, _holder)) {
      if (_holder != null && !started) return;
      _hold(member);
    }
    _show(report);
  }

  void _cleared(_SharedMediaSession member) {
    member.last = null;
    _loaded.remove(member);
    if (!identical(member, _holder)) return;
    final next = _loaded.lastOrNull;
    if (next == null) {
      _holder = null;
      _system.clear();
      return;
    }
    _hold(next);
    _show(next.last!);
  }

  void _hold(_SharedMediaSession member) {
    _holder = member;
    final actions = member.actions;
    if (actions != null) _system.bind(actions);
  }

  void _show(_MediaSessionReport report) => _system.update(
    item: report.item,
    playing: report.playing,
    position: report.position,
    duration: report.duration,
    speed: report.speed,
    skips: report.skips,
  );
}

/// One report a member made, kept so the system can be shown it later.
class _MediaSessionReport {
  const _MediaSessionReport({
    required this.item,
    required this.playing,
    required this.position,
    required this.duration,
    required this.speed,
    required this.skips,
  });

  final MediaSessionItem item;
  final bool playing;
  final Duration position;
  final Duration duration;
  final double speed;
  final bool skips;
}

/// One member's share of the system's session.
class _SharedMediaSession implements MediaSession {
  _SharedMediaSession(this._coordinator);

  final MediaSessionCoordinator _coordinator;

  /// What the system's controls do while this member holds them.
  MediaSessionActions? actions;

  /// The member's newest report, null when it has nothing loaded.
  _MediaSessionReport? last;

  @override
  void bind(MediaSessionActions actions) {
    this.actions = actions;
    _coordinator._bound(this);
  }

  @override
  void update({
    required MediaSessionItem item,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  }) => _coordinator._reported(
    this,
    _MediaSessionReport(
      item: item,
      playing: playing,
      position: position,
      duration: duration,
      speed: speed,
      skips: skips,
    ),
  );

  @override
  void clear() => _coordinator._cleared(this);
}
