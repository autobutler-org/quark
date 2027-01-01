import 'package:quark/models/photo_date.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show PhotoAdjustments, PhotoLensProfile;

class PhotoExif {
  final DateTime? dateTaken;
  final String? make;
  final String? model;
  final String? lens;
  final double? aperture;
  final String? shutterSpeed;
  final int? iso;
  final double? focalLength;
  final double? latitude;
  final double? longitude;

  /// Where the photo was taken, such as "Paris, France" or
  /// "Portland, Oregon, United States of America": the city or town
  /// nearest its GPS position, named by the Quark itself with no request
  /// leaving the device (#4334). Null without a position, or when no place
  /// lies near it.
  final String? place;

  const PhotoExif({
    this.dateTaken,
    this.make,
    this.model,
    this.lens,
    this.aperture,
    this.shutterSpeed,
    this.iso,
    this.focalLength,
    this.latitude,
    this.longitude,
    this.place,
  });

  factory PhotoExif.fromJson(Map<String, dynamic> json) => PhotoExif(
    dateTaken: json['dateTaken'] != null
        ? DateTime.tryParse(json['dateTaken'] as String)
        : null,
    make: json['make'] as String?,
    model: json['model'] as String?,
    lens: json['lens'] as String?,
    aperture: (json['aperture'] as num?)?.toDouble(),
    shutterSpeed: json['shutterSpeed'] as String?,
    iso: json['iso'] as int?,
    focalLength: (json['focalLength'] as num?)?.toDouble(),
    latitude: (json['latitude'] as num?)?.toDouble(),
    longitude: (json['longitude'] as num?)?.toDouble(),
    place: json['place'] as String?,
  );

  bool get hasCameraInfo =>
      make != null ||
      model != null ||
      lens != null ||
      aperture != null ||
      shutterSpeed != null ||
      iso != null ||
      focalLength != null;

  bool get hasLocation => latitude != null && longitude != null;
}

/// The capture date a photo is shown and sorted by, as the Quark reports it
/// (#4174): a person's correction when there is one, with the camera's own
/// beside it.
class PhotoTakenDate {
  /// The date in use.
  final PhotoDateValue current;

  /// Whether [current] is a correction rather than the camera's date.
  final bool edited;

  /// The date the file records, when [edited]; null when it records none.
  final PhotoDateValue? original;

  const PhotoTakenDate({
    required this.current,
    this.edited = false,
    this.original,
  });

  /// Reads the Quark's `date`, or null for one that does not parse.
  static PhotoTakenDate? fromJson(Map<String, dynamic> json) {
    final current = PhotoDateValue.fromJson(json);
    if (current == null) return null;
    final originalAt = json['originalTakenAt'] as String?;
    return PhotoTakenDate(
      current: current,
      edited: json['edited'] as bool? ?? false,
      original: originalAt == null
          ? null
          : PhotoDateValue.fromJson({
              'takenAt': originalAt,
              'offsetMinutes': json['originalOffsetMinutes'],
            }),
    );
  }
}

class AlbumRef {
  final int id;
  final String name;

  const AlbumRef({required this.id, required this.name});

  factory AlbumRef.fromJson(Map<String, dynamic> json) =>
      AlbumRef(id: json['id'] as int, name: json['name'] as String);
}

/// The short video a motion photo carries inside its own file, as the Quark
/// read it (#3502).
class MotionVideo {
  /// The video's size in bytes, zero when it is missing from the file.
  final int size;

  /// The video's length, zero when the Quark could not read it.
  final Duration duration;

  /// The video's codec, such as `h264` or `hevc`. Null when unread.
  final String? videoCodec;

  /// Why the Quark cannot play the video: `missing`, `damaged` or
  /// `unsupported_format`. Null for a video it read.
  final String? reason;

  const MotionVideo({
    this.size = 0,
    this.duration = Duration.zero,
    this.videoCodec,
    this.reason,
  });

  /// Whether the Quark read the video and can hand it to a player.
  bool get playable => reason == null;

  factory MotionVideo.fromJson(Map<String, dynamic> json) => MotionVideo(
    size: (json['size'] as int?) ?? 0,
    duration: Duration(milliseconds: (json['durationMs'] as int?) ?? 0),
    videoCodec: json['videoCodec'] as String?,
    reason: json['reason'] as String?,
  );
}

/// The frame of a Live Photo's motion the signed-in account sees in place of
/// the camera's still, its key photo (#4159).
class PhotoKeyFrame {
  /// The frame's time in the motion.
  final Duration offset;

  /// Whether this is the choice everyone sees, made by someone who can write
  /// the photo, rather than one account's own.
  final bool shared;

  /// Whether the signed-in account made this choice.
  final bool mine;

  /// Changes with each choice; the thumbnail version names it.
  final String version;

  /// Whether the Quark lost the rendered frame, as after a restore from a
  /// backup without it, so a client renders it again at [offset].
  final bool needsImage;

  const PhotoKeyFrame({
    required this.offset,
    this.shared = false,
    this.mine = false,
    required this.version,
    this.needsImage = false,
  });

  factory PhotoKeyFrame.fromJson(Map<String, dynamic> json) => PhotoKeyFrame(
    offset: Duration(milliseconds: (json['offsetMs'] as int?) ?? 0),
    shared: (json['shared'] as bool?) ?? false,
    mine: (json['mine'] as bool?) ?? false,
    version: (json['version'] as String?) ?? '',
    needsImage: (json['needsImage'] as bool?) ?? false,
  );
}

/// How a panorama or a 360 photo is projected, as the Quark read it from its
/// Photo Sphere XMP tags or, without them, its shape (#4192).
class PhotoProjection {
  /// Whether the photo is a 360 photo, a whole sphere to look around in,
  /// rather than a panorama to pan along.
  final bool isSphere;

  /// How far down the full sphere a 360 photo's image starts, from 0 at the
  /// zenith to 1 at the nadir.
  final double coverTop;

  /// How far down the full sphere a 360 photo's image ends.
  final double coverBottom;

  const PhotoProjection({
    required this.isSphere,
    this.coverTop = 0,
    this.coverBottom = 1,
  });

  /// Reads the Quark's `projection`, or null for a kind this app does not
  /// know how to show, which then opens flat.
  static PhotoProjection? fromJson(Map<String, dynamic> json) {
    final kind = json['kind'];
    if (kind != 'sphere' && kind != 'panorama') return null;
    return PhotoProjection(
      isSphere: kind == 'sphere',
      coverTop: (json['coverTop'] as num?)?.toDouble() ?? 0,
      coverBottom: (json['coverBottom'] as num?)?.toDouble() ?? 1,
    );
  }
}

/// What the Quark knows about one photo: its EXIF data, its caption, the
/// albums it is in, its saved rotation, whether it is a Live Photo or a motion photo, whether
/// it is HDR, whether it is a panorama or a 360 photo, its key photo, whether an edit
/// was saved over it, and whether the signed-in account archived it or made
/// it private.
class PhotoMetadata {
  final String fileName;
  final int fileSize;
  final DateTime mtime;
  final int width;
  final int height;

  /// Server-persisted rotation: 0/1/2/3 × 90° CW.
  final int rotationQuarters;

  /// Whether this photo is in the user's server-side favorites.
  final bool isFavorite;

  final PhotoExif? exif;

  /// The capture date in use and, when corrected, the camera's (#4174).
  /// Null for a photo with neither.
  final PhotoTakenDate? date;

  /// Whether the signed-in account may correct the date: it can write to the
  /// photo's folder.
  final bool canEditDate;

  final List<AlbumRef> albums;

  /// Relative path to a companion video (Live Photo). Null if not a Live Photo.
  final String? livePhotoVideoPath;

  /// Where the Quark keeps the file this photo held before an edit was saved
  /// over it (#4163), on the photo's own drive. Null for a photo never saved
  /// over, or reverted since.
  final String? originalPath;

  /// The light and color adjustments the adjust save that kept this photo's
  /// original rendered with (#4656), which **Copy edits** in the viewer
  /// copies. Null for a photo no adjust save went over, or written or
  /// reverted since.
  final PhotoAdjustments? editAdjustments;

  /// The video embedded in the photo's own file (a motion photo). Null when
  /// the file holds none.
  final MotionVideo? motionVideo;

  /// Whether the photo carries an HDR gain map (Ultra HDR, Apple's HDR gain
  /// map, ISO 21496-1), which an HDR screen shows brighter highlights with.
  final bool hdr;

  /// How the photo is projected when it is a panorama or a 360 photo. Null
  /// for a flat photo.
  final PhotoProjection? projection;

  /// Whether the signed-in account archived this photo (#3499). Another
  /// account's mark never shows here.
  final bool archived;

  /// Whether the signed-in account put this photo in its private collection
  /// (#3499).
  final bool isPrivate;

  /// Whether [exif]'s location was set or removed by hand on the Quark
  /// rather than read from the file (#4175). The file itself is untouched,
  /// so the location can be reverted to the file's own.
  final bool locationOverridden;

  /// Whether the signed-in account may set, remove or revert the location:
  /// it can write to the photo (#4175).
  final bool canEditLocation;

  /// The caption typed onto the photo in Quark (#4176), empty for none. It
  /// belongs to the photo: every account that can open it sees the same one.
  final String caption;

  /// The caption the file itself carries, written by a camera or a photo
  /// editor, empty for none. The photo shows it while [caption] is empty.
  final String embeddedCaption;

  /// Whether the signed-in account may change [caption], which needs write
  /// access to the photo.
  final bool canEditCaption;

  /// The frame of a Live Photo's motion shown in place of its still (#4159).
  /// Null while it shows the camera's still.
  final PhotoKeyFrame? keyFrame;

  /// The digest of the saved camera RAW development recipe (#6028), part of
  /// the photo's thumbnail version. Null when no RAW recipe is saved.
  final String? rawDevelopVersion;

  /// The automatic lens correction matched from lensfun for this photo's EXIF
  /// camera, lens, focal length, and aperture (#4510). Null when none matched.
  final PhotoLensProfile? lensProfile;

  const PhotoMetadata({
    required this.fileName,
    required this.fileSize,
    required this.mtime,
    required this.width,
    required this.height,
    this.rotationQuarters = 0,
    this.isFavorite = false,
    this.exif,
    this.date,
    this.canEditDate = false,
    required this.albums,
    this.livePhotoVideoPath,
    this.originalPath,
    this.editAdjustments,
    this.motionVideo,
    this.hdr = false,
    this.projection,
    this.archived = false,
    this.isPrivate = false,
    this.locationOverridden = false,
    this.canEditLocation = false,
    this.caption = '',
    this.embeddedCaption = '',
    this.canEditCaption = false,
    this.keyFrame,
    this.rawDevelopVersion,
    this.lensProfile,
  });

  /// The caption the photo shows: the typed one, or else the file's own.
  String get shownCaption => caption.isNotEmpty ? caption : embeddedCaption;

  /// This metadata with [caption] as the typed caption, for a save that
  /// succeeded.
  PhotoMetadata withCaption(String caption) => PhotoMetadata(
    fileName: fileName,
    fileSize: fileSize,
    mtime: mtime,
    width: width,
    height: height,
    rotationQuarters: rotationQuarters,
    isFavorite: isFavorite,
    exif: exif,
    albums: albums,
    livePhotoVideoPath: livePhotoVideoPath,
    originalPath: originalPath,
    editAdjustments: editAdjustments,
    motionVideo: motionVideo,
    hdr: hdr,
    projection: projection,
    archived: archived,
    isPrivate: isPrivate,
    locationOverridden: locationOverridden,
    canEditLocation: canEditLocation,
    caption: caption,
    embeddedCaption: embeddedCaption,
    canEditCaption: canEditCaption,
    keyFrame: keyFrame,
    rawDevelopVersion: rawDevelopVersion,
    lensProfile: lensProfile,
  );

  /// Whether an edit was saved over this photo, so it can be reverted.
  bool get isEdited => originalPath != null;

  /// Whether the photo has a moving part: a companion video beside it, or a
  /// video embedded in its file, playable or not.
  bool get isLivePhoto => livePhotoVideoPath != null || motionVideo != null;

  /// Whether the Quark has a clip to export (#4520): one beside the photo, or
  /// an embedded video still in the file, playable here or not. A video an
  /// app stripped from the file leaves nothing to export.
  bool get canExportClip =>
      livePhotoVideoPath != null ||
      (motionVideo != null && motionVideo!.reason != 'missing');

  factory PhotoMetadata.fromJson(Map<String, dynamic> json) => PhotoMetadata(
    fileName: json['fileName'] as String,
    fileSize: json['fileSize'] as int,
    mtime: DateTime.fromMillisecondsSinceEpoch((json['mtime'] as int) * 1000),
    width: json['width'] as int,
    height: json['height'] as int,
    rotationQuarters: (json['rotationQuarters'] as int?) ?? 0,
    isFavorite: (json['isFavorite'] as bool?) ?? false,
    exif: json['exif'] != null
        ? PhotoExif.fromJson(json['exif'] as Map<String, dynamic>)
        : null,
    date: json['date'] is Map<String, dynamic>
        ? PhotoTakenDate.fromJson(json['date'] as Map<String, dynamic>)
        : null,
    canEditDate: (json['canEditDate'] as bool?) ?? false,
    albums: (json['albums'] as List<dynamic>)
        .map((e) => AlbumRef.fromJson(e as Map<String, dynamic>))
        .toList(),
    livePhotoVideoPath: json['livePhotoVideoPath'] as String?,
    originalPath: json['originalPath'] as String?,
    editAdjustments: json['editAdjustments'] is Map<String, dynamic>
        ? PhotoAdjustments.fromJson(
            json['editAdjustments'] as Map<String, dynamic>,
          )
        : null,
    motionVideo: json['motionVideo'] != null
        ? MotionVideo.fromJson(json['motionVideo'] as Map<String, dynamic>)
        : null,
    hdr: (json['hdr'] as bool?) ?? false,
    projection: json['projection'] != null
        ? PhotoProjection.fromJson(json['projection'] as Map<String, dynamic>)
        : null,
    archived: (json['archived'] as bool?) ?? false,
    isPrivate: (json['private'] as bool?) ?? false,
    locationOverridden: (json['locationOverridden'] as bool?) ?? false,
    canEditLocation: (json['canEditLocation'] as bool?) ?? false,
    caption: (json['caption'] as String?) ?? '',
    embeddedCaption: (json['embeddedCaption'] as String?) ?? '',
    canEditCaption: (json['canEditCaption'] as bool?) ?? false,
    keyFrame: json['keyFrame'] != null
        ? PhotoKeyFrame.fromJson(json['keyFrame'] as Map<String, dynamic>)
        : null,
    rawDevelopVersion: json['rawDevelopVersion'] as String?,
    lensProfile: json['lensProfile'] is Map<String, dynamic>
        ? PhotoLensProfile.fromJson(json['lensProfile'] as Map<String, dynamic>)
        : null,
  );
}
