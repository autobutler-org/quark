import 'package:flutter/foundation.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Where an entry in the music play queue came from (#3000).
enum QueueOrigin {
  /// Queued by hand via "Play next" or "Add to queue". Never shuffled.
  manual,

  /// Part of the album, playlist, artist, genre, or library playback started
  /// from.
  context,
}

/// One concrete occurrence of a [MusicTrack] inside the play queue (#3000).
///
/// Wrapping each track with a monotonic [entryId] lets duplicate songs in a
/// playlist or manual queue stay distinct across reordering, removal, and
/// gapless handoff checks. [albumGroupId] marks tracks queued together as an
/// album unit so ReplayGain album leveling stays accurate.
@immutable
class MusicQueueEntry {
  /// Creates a queue entry with unique [entryId].
  const MusicQueueEntry({
    required this.entryId,
    required this.track,
    required this.origin,
    this.albumGroupId,
  });

  /// Decodes a persisted v2 entry object or legacy v1 bare track JSON object.
  factory MusicQueueEntry.fromJson(
    Map<String, dynamic> json, {
    required int Function() nextEntryId,
    QueueOrigin defaultOrigin = QueueOrigin.context,
  }) {
    if (json['track'] is Map<String, dynamic> || json['t'] is List) {
      final rawTrack = json['track'] ?? json['t'];
      final origin =
          QueueOrigin.values.asNameMap()[json['origin']] ?? defaultOrigin;
      return MusicQueueEntry(
        entryId: nextEntryId(),
        track: decodeCompactMusicTrack(rawTrack),
        origin: origin,
        albumGroupId: json['albumGroupId']?.toString(),
      );
    }
    return MusicQueueEntry(
      entryId: nextEntryId(),
      track: MusicTrack.fromJson(json),
      origin: defaultOrigin,
    );
  }

  /// Monotonically increasing local identity for this occurrence.
  final int entryId;

  /// The song metadata for this entry.
  final MusicTrack track;

  /// Whether this entry came from the manual queue or the source context.
  final QueueOrigin origin;

  /// Shared group identifier when tracks were added together as an album unit.
  final String? albumGroupId;

  /// Returns a copy pointing at [nextTrack] while preserving [entryId],
  /// [origin], and [albumGroupId].
  MusicQueueEntry copyWithTrack(MusicTrack nextTrack) => MusicQueueEntry(
    entryId: entryId,
    track: nextTrack,
    origin: origin,
    albumGroupId: albumGroupId,
  );

  /// Serializes this entry for device-local persistence.
  Map<String, Object?> toJson() => {
    'track': track.toJson(),
    'origin': origin.name,
    if (albumGroupId != null) 'albumGroupId': albumGroupId,
  };
}

/// What kind of list music playback started from (#3000).
enum MusicQueueContextKind {
  album,
  playlist,
  artist,
  genre,
  library,
  search,
  history,
  smartPlaylist,
  files,
  work,
}

/// Identifies the source list behind the queue's upcoming tracks (#3000),
/// powering plain-language queue headings such as "Next from Kind of Blue".
@immutable
class MusicQueueSource {
  /// Creates a source descriptor.
  const MusicQueueSource({
    required this.kind,
    required this.title,
    this.id = '',
  });

  /// Decodes a persisted source descriptor, or null when absent or invalid.
  static MusicQueueSource? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final kind = MusicQueueContextKind.values.asNameMap()[raw['kind']];
    if (kind == null) return null;
    return MusicQueueSource(
      kind: kind,
      title: raw['title']?.toString() ?? '',
      id: raw['id']?.toString() ?? '',
    );
  }

  /// Category of the source list.
  final MusicQueueContextKind kind;

  /// Plain-language title shown to the listener (e.g. album or playlist name).
  final String title;

  /// Optional stable identifier (such as an album key or playlist name).
  final String id;

  /// Section heading for upcoming context tracks in the queue sheet.
  String get upcomingHeading =>
      title.trim().isEmpty ? 'Next up' : 'Next from ${title.trim()}';

  /// Serializes this source for device-local persistence.
  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'title': title,
    if (id.isNotEmpty) 'id': id,
  };

  @override
  bool operator ==(Object other) =>
      other is MusicQueueSource &&
      other.kind == kind &&
      other.title == title &&
      other.id == id;

  @override
  int get hashCode => Object.hash(kind, title, id);
}

/// One entry in the session playback history stack (#3000), powering
/// "Previous" across both manual-queue and context tracks.
@immutable
class MusicQueueHistoryEntry {
  /// Records [entry] along with where the context stood when it played.
  const MusicQueueHistoryEntry({
    required this.entry,
    required this.contextPosition,
    this.contextTrackIndex,
    this.contextId = 0,
  });

  /// Decodes a persisted history entry.
  factory MusicQueueHistoryEntry.fromJson(
    Map<String, dynamic> json, {
    required int Function() nextEntryId,
  }) => MusicQueueHistoryEntry(
    entry: MusicQueueEntry.fromJson(
      json['entry'] as Map<String, dynamic>,
      nextEntryId: nextEntryId,
    ),
    contextPosition: (json['contextPosition'] as num?)?.toInt() ?? 0,
    contextTrackIndex: (json['contextTrackIndex'] as num?)?.toInt(),
    contextId: (json['contextId'] as num?)?.toInt() ?? 0,
  );

  /// The track entry that was played.
  final MusicQueueEntry entry;

  /// Position in the active order when [entry] played.
  final int contextPosition;

  /// Index in the context list corresponding to the context anchor, if any.
  final int? contextTrackIndex;

  /// Generation id of the context active when [entry] played.
  final int contextId;

  /// Returns a copy with [entry] updated to [nextEntry].
  MusicQueueHistoryEntry copyWithEntry(MusicQueueEntry nextEntry) =>
      MusicQueueHistoryEntry(
        entry: nextEntry,
        contextPosition: contextPosition,
        contextTrackIndex: contextTrackIndex,
        contextId: contextId,
      );

  /// Serializes this history record for device-local persistence.
  Map<String, Object?> toJson() => {
    'entry': entry.toJson(),
    'contextPosition': contextPosition,
    if (contextTrackIndex != null) 'contextTrackIndex': contextTrackIndex,
    'contextId': contextId,
  };
}

/// Immutable queue state captured before a user edit so Undo can restore the
/// exact queue, history, and context without reloading an unchanged track
/// (#3000).
@immutable
class MusicQueueSnapshot {
  /// Captures a snapshot of every mutable queue field.
  const MusicQueueSnapshot({
    required this.context,
    required this.contextEntries,
    required this.contextId,
    required this.order,
    required this.nextCycleOrder,
    required this.position,
    required this.queued,
    required this.current,
    required this.fromQueue,
    required this.shuffleMode,
    required this.lastActiveShuffleMode,
    required this.repeat,
    required this.source,
    required this.playedIndices,
    required this.history,
  });

  final List<MusicTrack> context;
  final List<MusicQueueEntry> contextEntries;
  final int contextId;
  final List<int> order;
  final List<int>? nextCycleOrder;
  final int position;
  final List<MusicQueueEntry> queued;
  final MusicQueueEntry? current;
  final bool fromQueue;
  final MusicQueueShuffleMode shuffleMode;
  final MusicQueueShuffleMode lastActiveShuffleMode;
  final MusicRepeatMode repeat;
  final MusicQueueSource? source;
  final Set<int> playedIndices;
  final List<MusicQueueHistoryEntry> history;
}

/// Encodes [track] as a compact positional tuple for v2 context persistence
/// (~60% smaller than repeating field names on large libraries).
List<Object> encodeCompactMusicTrack(MusicTrack track) => [
  track.relPath,
  track.serial,
  track.title,
  track.artist,
  track.albumArtist,
  track.album,
  track.albumKey,
  track.genre,
  track.trackNo,
  track.discNo,
  track.year,
  track.durationMs,
  track.hasCover ? 1 : 0,
];

/// Decodes either a v2 compact positional tuple or a legacy v1 JSON map into a
/// [MusicTrack].
MusicTrack decodeCompactMusicTrack(Object? raw) {
  if (raw is Map<String, dynamic>) {
    return MusicTrack.fromJson(raw);
  }
  if (raw is List && raw.length >= 13) {
    return MusicTrack(
      relPath: raw[0]?.toString() ?? '',
      serial: raw[1]?.toString() ?? '',
      title: raw[2]?.toString() ?? '',
      artist: raw[3]?.toString() ?? '',
      albumArtist: raw[4]?.toString() ?? '',
      album: raw[5]?.toString() ?? '',
      albumKey: raw[6]?.toString() ?? '',
      genre: raw[7]?.toString() ?? '',
      trackNo: (raw[8] as num?)?.toInt() ?? 0,
      discNo: (raw[9] as num?)?.toInt() ?? 0,
      year: (raw[10] as num?)?.toInt() ?? 0,
      durationMs: (raw[11] as num?)?.toInt() ?? 0,
      hasCover: raw[12] == 1 || raw[12] == true,
    );
  }
  throw const FormatException('invalid persisted music track');
}
