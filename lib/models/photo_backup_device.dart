/// What a device read from its own photo library (#3569).
class DeviceLibrary {
  /// Creates a library holding [count] photos.
  const DeviceLibrary({required this.count, this.newestAt, this.checkedAt});

  /// How many photos the library holds.
  final int count;

  /// When the newest of them was made, or null for an empty library.
  final DateTime? newestAt;

  /// When the device told the Quark so, by the Quark's clock. Null on a
  /// library just read and not yet reported.
  final DateTime? checkedAt;
}

/// One device an account copies photos from, as
/// `GET /api/v0/photos/backup-devices` lists it (#3569): what the Quark holds
/// from it, beside what the device last said about its own library.
class PhotoBackupDevice {
  /// Creates a device.
  const PhotoBackupDevice({
    required this.id,
    required this.platform,
    this.photoCount = 0,
    this.lastUploadAt,
    this.newestTakenAt,
    this.library,
  });

  /// Parses one entry of the response's `devices`.
  factory PhotoBackupDevice.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final platform = json['platform'];
    if (id is! String || platform is! String) {
      throw const FormatException('Invalid backup device');
    }
    final library = json['library'];
    return PhotoBackupDevice(
      id: id,
      platform: platform,
      photoCount: json['photoCount'] as int? ?? 0,
      lastUploadAt: _date(json['lastUploadAt']),
      newestTakenAt: _date(json['newestTakenAt']),
      library: library is Map<String, dynamic>
          ? DeviceLibrary(
              count: library['count'] as int? ?? 0,
              newestAt: _date(library['newestAt']),
              checkedAt: _date(library['checkedAt']),
            )
          : null,
    );
  }

  /// The id the app made up on that device.
  final String id;

  /// `android`, `ios`, `linux`, `macos`, `web` or `windows`.
  final String platform;

  /// How many photos the device copied that are still on the Quark.
  final int photoCount;

  /// When the device last copied a photo, or null if it never has.
  final DateTime? lastUploadAt;

  /// The latest capture date among the copied photos, as the photo's own
  /// data spells it, with no time zone: good for showing a day, not for
  /// comparing against a clock. Null while the Quark has read none.
  final DateTime? newestTakenAt;

  /// What the device last said its library holds, or null for a device that
  /// cannot read it.
  final DeviceLibrary? library;

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.parse(raw) : null;
}
