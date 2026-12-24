import 'package:quark/models/music_album.dart';
import 'package:quark/models/music_track.dart';

/// One credited composer in the Quark's music library, as
/// `GET /api/v0/music/composers` lists it.
class MusicComposer {
  const MusicComposer({
    required this.name,
    this.sortName = '',
    this.workCount = 0,
    this.recordingCount = 0,
    this.trackCount = 0,
    this.coverSerial = '',
    this.coverPath = '',
  });

  factory MusicComposer.fromJson(Map<String, dynamic> json) => MusicComposer(
    name: json['name']?.toString() ?? '',
    sortName: json['sortName']?.toString() ?? '',
    workCount: (json['workCount'] as num?)?.toInt() ?? 0,
    recordingCount: (json['recordingCount'] as num?)?.toInt() ?? 0,
    trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
    coverSerial: json['coverSerial']?.toString() ?? '',
    coverPath: json['coverPath']?.toString() ?? '',
  );

  final String name;
  final String sortName;
  final int workCount;
  final int recordingCount;
  final int trackCount;
  final String coverSerial;
  final String coverPath;
}

/// One grouped classical composition, as `GET /api/v0/music/works` lists it.
class MusicWork {
  const MusicWork({
    required this.workKey,
    required this.title,
    this.composer = '',
    this.catalogNo = '',
    this.recordingCount = 0,
    this.trackCount = 0,
    this.coverSerial = '',
    this.coverPath = '',
  });

  factory MusicWork.fromJson(Map<String, dynamic> json) => MusicWork(
    workKey: json['workKey']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    composer: json['composer']?.toString() ?? '',
    catalogNo: json['catalogNo']?.toString() ?? '',
    recordingCount: (json['recordingCount'] as num?)?.toInt() ?? 0,
    trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
    coverSerial: json['coverSerial']?.toString() ?? '',
    coverPath: json['coverPath']?.toString() ?? '',
  );

  final String workKey;
  final String title;
  final String composer;
  final String catalogNo;
  final int recordingCount;
  final int trackCount;
  final String coverSerial;
  final String coverPath;
}

/// One performance recording of a [MusicWork], grouping its movement tracks
/// in playback order.
class MusicRecording {
  const MusicRecording({
    required this.recordingKey,
    this.albumKey = '',
    this.albumTitle = '',
    this.year = 0,
    this.conductor = '',
    this.ensemble = '',
    this.soloist = '',
    this.albumArtist = '',
    this.durationMs = 0,
    this.coverSerial = '',
    this.coverPath = '',
    this.movements = const [],
  });

  factory MusicRecording.fromJson(Map<String, dynamic> json) => MusicRecording(
    recordingKey: json['recordingKey']?.toString() ?? '',
    albumKey: json['albumKey']?.toString() ?? '',
    albumTitle: json['albumTitle']?.toString() ?? '',
    year: (json['year'] as num?)?.toInt() ?? 0,
    conductor: json['conductor']?.toString() ?? '',
    ensemble: json['ensemble']?.toString() ?? '',
    soloist: json['soloist']?.toString() ?? '',
    albumArtist: json['albumArtist']?.toString() ?? '',
    durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
    coverSerial: json['coverSerial']?.toString() ?? '',
    coverPath: json['coverPath']?.toString() ?? '',
    movements: [
      if (json['movements'] is List)
        for (final item in json['movements'] as List)
          if (item is Map<String, dynamic>) MusicTrack.fromJson(item),
    ],
  );

  final String recordingKey;
  final String albumKey;
  final String albumTitle;
  final int year;
  final String conductor;
  final String ensemble;
  final String soloist;
  final String albumArtist;
  final int durationMs;
  final String coverSerial;
  final String coverPath;
  final List<MusicTrack> movements;
}

/// Full detail for one classical work from `GET /api/v0/music/works/{workKey}`.
class MusicWorkDetail {
  const MusicWorkDetail({
    required this.workKey,
    required this.title,
    this.composer = '',
    this.catalogNo = '',
    this.mbWorkId = '',
    this.recordings = const [],
  });

  factory MusicWorkDetail.fromJson(Map<String, dynamic> json) =>
      MusicWorkDetail(
        workKey: json['workKey']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        composer: json['composer']?.toString() ?? '',
        catalogNo: json['catalogNo']?.toString() ?? '',
        mbWorkId: json['mbWorkId']?.toString() ?? '',
        recordings: [
          if (json['recordings'] is List)
            for (final item in json['recordings'] as List)
              if (item is Map<String, dynamic>) MusicRecording.fromJson(item),
        ],
      );

  final String workKey;
  final String title;
  final String composer;
  final String catalogNo;
  final String mbWorkId;
  final List<MusicRecording> recordings;
}

/// One performed recording entry on [MusicPersonDetail].
class MusicPersonRecording {
  const MusicPersonRecording({
    required this.role,
    required this.recordingKey,
    this.instrument = '',
    this.workKey = '',
    this.workTitle = '',
    this.composer = '',
    this.albumKey = '',
    this.albumTitle = '',
    this.year = 0,
    this.trackCount = 0,
    this.durationMs = 0,
    this.coverSerial = '',
    this.coverPath = '',
  });

  factory MusicPersonRecording.fromJson(Map<String, dynamic> json) =>
      MusicPersonRecording(
        role: json['role']?.toString() ?? '',
        instrument: json['instrument']?.toString() ?? '',
        workKey: json['workKey']?.toString() ?? '',
        workTitle: json['workTitle']?.toString() ?? '',
        composer: json['composer']?.toString() ?? '',
        recordingKey: json['recordingKey']?.toString() ?? '',
        albumKey: json['albumKey']?.toString() ?? '',
        albumTitle: json['albumTitle']?.toString() ?? '',
        year: (json['year'] as num?)?.toInt() ?? 0,
        trackCount: (json['trackCount'] as num?)?.toInt() ?? 0,
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        coverSerial: json['coverSerial']?.toString() ?? '',
        coverPath: json['coverPath']?.toString() ?? '',
      );

  final String role;
  final String instrument;
  final String workKey;
  final String workTitle;
  final String composer;
  final String recordingKey;
  final String albumKey;
  final String albumTitle;
  final int year;
  final int trackCount;
  final int durationMs;
  final String coverSerial;
  final String coverPath;
}

/// Multi-role view for one musician from `GET /api/v0/music/people/{name}`.
class MusicPersonDetail {
  const MusicPersonDetail({
    required this.name,
    this.roles = const [],
    this.worksComposed = const [],
    this.recordingsPerformed = const [],
    this.albums = const [],
  });

  factory MusicPersonDetail.fromJson(Map<String, dynamic> json) =>
      MusicPersonDetail(
        name: json['name']?.toString() ?? '',
        roles: [
          if (json['roles'] is List)
            for (final r in json['roles'] as List) r.toString(),
        ],
        worksComposed: [
          if (json['worksComposed'] is List)
            for (final item in json['worksComposed'] as List)
              if (item is Map<String, dynamic>) MusicWork.fromJson(item),
        ],
        recordingsPerformed: [
          if (json['recordingsPerformed'] is List)
            for (final item in json['recordingsPerformed'] as List)
              if (item is Map<String, dynamic>)
                MusicPersonRecording.fromJson(item),
        ],
        albums: [
          if (json['albums'] is List)
            for (final item in json['albums'] as List)
              if (item is Map<String, dynamic>) MusicAlbum.fromJson(item),
        ],
      );

  final String name;
  final List<String> roles;
  final List<MusicWork> worksComposed;
  final List<MusicPersonRecording> recordingsPerformed;
  final List<MusicAlbum> albums;
}
