import 'package:quark_widgets/quark_widgets.dart' show PanoramaKind;

/// Represents a paginated response from the /api/v1/photos endpoint.
class PaginatedPhotosResponse {
  final List<PhotoItem> photos;
  final int total;
  final int offset;
  final int limit;

  /// How many photos the Quark has still to read a capture date for, sent
  /// only under the date-taken sort. Until it is zero, those photos sort by
  /// their date added, so a client asks again (#3356).
  final int pendingDates;

  /// Whether the account's photo folders setting leaves some folders out of
  /// the listing (#4172), so Photos can say why a picture in Files is not
  /// here.
  final bool folderFilter;

  const PaginatedPhotosResponse({
    required this.photos,
    required this.total,
    required this.offset,
    required this.limit,
    this.pendingDates = 0,
    this.folderFilter = false,
  });

  factory PaginatedPhotosResponse.fromJson(Map<String, dynamic> json) {
    final photosList =
        (json['photos'] as List<dynamic>?)
            ?.map((item) => PhotoItem.fromJson(item as Map<String, dynamic>))
            .toList(growable: false) ??
        const <PhotoItem>[];

    return PaginatedPhotosResponse(
      photos: photosList,
      total: json['total'] as int? ?? 0,
      offset: json['offset'] as int? ?? 0,
      limit: json['limit'] as int? ?? 50,
      pendingDates: json['pendingDates'] as int? ?? 0,
      folderFilter: json['folderFilter'] as bool? ?? false,
    );
  }
}

/// A photo returned by the paginated photos endpoint.
class PhotoItem {
  final String relPath;
  final String fileName;
  final int size;
  final int mtime;
  final String serial;
  final bool hasLiveVideo;

  /// When the photo was taken, from its EXIF data, in Unix seconds. Sent only
  /// under the date-taken sort, and only once the Quark has read it (#2592),
  /// which the listing itself does for a photo never read before (#3356).
  final int? takenAt;

  /// The photo's saved rotation in quarter turns clockwise, 0 to 3. With
  /// [mtime] it is the thumbnail version the grid puts in the thumbnail URL,
  /// so a rotated photo gets a new URL (#4217).
  final int rotationQuarters;

  /// The version of the key photo a Live Photo shows in place of its still
  /// (#4159), null while it shows the still. It is part of the thumbnail
  /// version too, so choosing a frame gives the photo a new thumbnail URL.
  final String? keyFrameVersion;

  /// The digest of the saved camera RAW development recipe (#6028), part of
  /// the thumbnail version so saving a recipe gives the photo a new URL.
  final String? rawDevelopVersion;

  /// Whether this is a video, which the library lists beside its photos
  /// (#3428). A Live Photo's companion video is never listed on its own; it
  /// sets its photo's [hasLiveVideo] instead.
  final bool isVideo;

  /// A video's length, from its headers. Null for a photo, and for a video
  /// whose container the Quark cannot read.
  final Duration? duration;

  /// The RAW+JPEG pair or burst the photo belongs to, null for none (#4184).
  /// A stack's photos arrive one after another, its pick first, and the grid
  /// folds the run into one tile.
  final String? stackId;

  /// `raw` or `burst`, beside [stackId].
  final String? stackKind;

  /// Whether the photo is a panorama or a 360 photo, which the grid marks
  /// (#4505). Null for a flat photo, one the Quark has not read yet, and a
  /// kind this app does not know.
  final PanoramaKind? projection;

  /// Whether the photo is in the household's shared library (#4181), whoever
  /// added it.
  final bool inSharedLibrary;

  const PhotoItem({
    required this.relPath,
    required this.fileName,
    required this.size,
    required this.mtime,
    required this.serial,
    this.hasLiveVideo = false,
    this.takenAt,
    this.rotationQuarters = 0,
    this.keyFrameVersion,
    this.rawDevelopVersion,
    this.isVideo = false,
    this.duration,
    this.stackId,
    this.stackKind,
    this.projection,
    this.inSharedLibrary = false,
  });

  factory PhotoItem.fromJson(Map<String, dynamic> json) {
    return PhotoItem(
      relPath: json['relPath'] as String? ?? '',
      fileName: json['fileName'] as String? ?? '',
      size: json['size'] as int? ?? 0,
      mtime: json['mtime'] as int? ?? 0,
      serial: json['serial'] as String? ?? '',
      hasLiveVideo: json['hasLiveVideo'] as bool? ?? false,
      takenAt: json['takenAt'] as int?,
      rotationQuarters: json['rotationQuarters'] as int? ?? 0,
      keyFrameVersion: json['keyFrameVersion'] as String?,
      rawDevelopVersion: json['rawDevelopVersion'] as String?,
      isVideo: json['isVideo'] as bool? ?? false,
      duration: switch (json['durationMs']) {
        final int ms when ms > 0 => Duration(milliseconds: ms),
        _ => null,
      },
      stackId: json['stackId'] as String?,
      stackKind: json['stackKind'] as String?,
      projection: switch (json['projection']) {
        'panorama' => PanoramaKind.panorama,
        'sphere' => PanoramaKind.sphere,
        _ => null,
      },
      inSharedLibrary: json['inSharedLibrary'] as bool? ?? false,
    );
  }

  /// The photo as [PhotoItem.fromJson] reads it, for the listing snapshot a
  /// cold launch shows (#1781).
  Map<String, dynamic> toJson() => {
    'relPath': relPath,
    'fileName': fileName,
    'size': size,
    'mtime': mtime,
    'serial': serial,
    if (hasLiveVideo) 'hasLiveVideo': true,
    if (takenAt != null) 'takenAt': takenAt,
    if (rotationQuarters != 0) 'rotationQuarters': rotationQuarters,
    if (keyFrameVersion != null) 'keyFrameVersion': keyFrameVersion,
    if (rawDevelopVersion != null) 'rawDevelopVersion': rawDevelopVersion,
    if (isVideo) 'isVideo': true,
    if (duration case final duration?) 'durationMs': duration.inMilliseconds,
    if (stackId != null) 'stackId': stackId,
    if (stackKind != null) 'stackKind': stackKind,
    if (projection case final projection?) 'projection': projection.name,
    if (inSharedLibrary) 'inSharedLibrary': true,
  };
}
