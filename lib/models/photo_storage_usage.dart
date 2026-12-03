/// Where the photo and video space went, as `GET /api/v0/photos/storage`
/// reports it (#4189): the caller's totals per drive, an admin's split by
/// account, and what each drive's trash holds.
class PhotoStorageUsage {
  /// Creates the usage.
  const PhotoStorageUsage({
    required this.drives,
    this.accounts = const [],
    this.trash = const [],
  });

  /// The caller's photos and videos on each drive holding any.
  final List<DriveMediaUsage> drives;

  /// The same split by the account owning each folder; empty unless the
  /// caller is an admin. An empty name is folders nobody owns.
  final List<AccountMediaUsage> accounts;

  /// What the caller can see in each drive's trash.
  final List<DriveTrashUsage> trash;

  /// Every drive's trash added up.
  int get trashBytes => trash.fold(0, (sum, t) => sum + t.bytes);

  /// Reads the response body.
  factory PhotoStorageUsage.fromJson(Map<String, dynamic> json) =>
      PhotoStorageUsage(
        drives: DriveMediaUsage.listFromJson(json['drives']),
        accounts: [
          for (final a in json['accounts'] as List<dynamic>? ?? const [])
            AccountMediaUsage.fromJson(a as Map<String, dynamic>),
        ],
        trash: [
          for (final t in json['trash'] as List<dynamic>? ?? const [])
            DriveTrashUsage.fromJson(t as Map<String, dynamic>),
        ],
      );
}

/// The space photos and videos take on one drive.
class DriveMediaUsage {
  /// Creates the usage of the drive [serial].
  const DriveMediaUsage({
    required this.serial,
    this.photoBytes = 0,
    this.photoCount = 0,
    this.videoBytes = 0,
    this.videoCount = 0,
  });

  /// The drive, empty for the internal one.
  final String serial;
  final int photoBytes;
  final int photoCount;
  final int videoBytes;
  final int videoCount;

  /// Reads one drive's entry.
  factory DriveMediaUsage.fromJson(Map<String, dynamic> json) =>
      DriveMediaUsage(
        serial: json['serial'] as String? ?? '',
        photoBytes: json['photoBytes'] as int? ?? 0,
        photoCount: json['photoCount'] as int? ?? 0,
        videoBytes: json['videoBytes'] as int? ?? 0,
        videoCount: json['videoCount'] as int? ?? 0,
      );

  /// Reads a list of drive entries; anything but a list is none.
  static List<DriveMediaUsage> listFromJson(Object? json) => [
    for (final d in json as List<dynamic>? ?? const [])
      DriveMediaUsage.fromJson(d as Map<String, dynamic>),
  ];
}

/// The space photos and videos take in the folders one account owns.
class AccountMediaUsage {
  /// Creates the usage of the account [name].
  const AccountMediaUsage({required this.name, required this.drives});

  /// The account or group, empty for folders nobody owns.
  final String name;

  /// Its usage on each drive.
  final List<DriveMediaUsage> drives;

  /// Reads one account's entry.
  factory AccountMediaUsage.fromJson(Map<String, dynamic> json) =>
      AccountMediaUsage(
        name: json['name'] as String? ?? '',
        drives: DriveMediaUsage.listFromJson(json['drives']),
      );
}

/// What one drive's trash holds, of what the caller can see.
class DriveTrashUsage {
  /// Creates the trash usage of the drive [serial].
  const DriveTrashUsage({required this.serial, this.bytes = 0, this.count = 0});

  /// The drive, empty for the internal one.
  final String serial;
  final int bytes;
  final int count;

  /// Reads one drive's trash entry.
  factory DriveTrashUsage.fromJson(Map<String, dynamic> json) =>
      DriveTrashUsage(
        serial: json['serial'] as String? ?? '',
        bytes: json['bytes'] as int? ?? 0,
        count: json['count'] as int? ?? 0,
      );
}
