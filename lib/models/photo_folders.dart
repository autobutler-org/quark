/// How an account's photo folders shape Photos (#4172).
enum PhotoFolderMode {
  /// Every folder except the listed ones, the default.
  exclude,

  /// Only the listed folders.
  include,
}

/// One folder on one drive, which covers its subfolders too.
class PhotoFolderRule {
  /// Creates a rule for [path] on the drive [serial].
  const PhotoFolderRule({required this.serial, required this.path});

  /// Reads a rule as `/settings/me` sends it.
  factory PhotoFolderRule.fromJson(Map<String, dynamic> json) =>
      PhotoFolderRule(
        serial: json['serial'] as String? ?? '',
        path: json['path'] as String? ?? '',
      );

  /// The drive, `''` for the internal one.
  final String serial;

  /// The folder, relative to the drive and without a leading slash. `''` is
  /// the whole drive.
  final String path;

  /// The rule as `/settings/me` takes it.
  Map<String, dynamic> toJson() => {'serial': serial, 'path': path};

  @override
  bool operator ==(Object other) =>
      other is PhotoFolderRule && other.serial == serial && other.path == path;

  @override
  int get hashCode => Object.hash(serial, path);
}

/// The folders one account lets into Photos: everything except [folders],
/// or only [folders]. With no folders, every folder shows in either mode.
class PhotoFolders {
  /// Creates the setting.
  const PhotoFolders({
    this.mode = PhotoFolderMode.exclude,
    this.folders = const [],
  });

  /// Reads the `photoFolders` field of `/settings/me`, the default for
  /// anything that is not an object.
  factory PhotoFolders.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return const PhotoFolders();
    final folders = json['folders'];
    return PhotoFolders(
      mode: json['mode'] == 'include'
          ? PhotoFolderMode.include
          : PhotoFolderMode.exclude,
      folders: [
        if (folders is List)
          for (final rule in folders)
            if (rule is Map<String, dynamic>) PhotoFolderRule.fromJson(rule),
      ],
    );
  }

  /// Whether the listed folders are left out or are all that shows.
  final PhotoFolderMode mode;

  /// The folders, each at most once.
  final List<PhotoFolderRule> folders;

  /// The setting as the `photoFolders` field of `/settings/me` takes it.
  Map<String, dynamic> toJson() => {
    'mode': mode.name,
    'folders': [for (final rule in folders) rule.toJson()],
  };

  /// A copy with [mode] or [folders] replaced.
  PhotoFolders copyWith({
    PhotoFolderMode? mode,
    List<PhotoFolderRule>? folders,
  }) => PhotoFolders(mode: mode ?? this.mode, folders: folders ?? this.folders);
}
