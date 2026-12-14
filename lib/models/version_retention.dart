/// How long a folder keeps its files' automatic versions, and what its
/// versions use, as `/api/v0/versions/retention` describes them.
class VersionRetention {
  const VersionRetention({
    required this.policy,
    required this.defaults,
    required this.usage,
    this.isCustom = false,
  });

  /// What the folder keeps now.
  final VersionPolicy policy;

  /// What a folder keeps when it sets nothing.
  final VersionPolicy defaults;

  /// Every version in the folder, a trashed file's included.
  final VersionUsage usage;

  /// Whether the folder set [policy] itself rather than following [defaults].
  final bool isCustom;

  factory VersionRetention.fromJson(Map<String, dynamic> json) =>
      VersionRetention(
        policy: VersionPolicy.fromJson(_map(json['policy'])),
        defaults: VersionPolicy.fromJson(_map(json['default'])),
        usage: VersionUsage.fromJson(_map(json['usage'])),
        isCustom: json['custom'] == true,
      );
}

/// How many automatic versions of each file a folder keeps, and for how many
/// days.
class VersionPolicy {
  const VersionPolicy({required this.maxVersions, required this.maxAgeDays});

  /// The Quark's default, for a folder that has not loaded yet.
  static const VersionPolicy fallback = VersionPolicy(
    maxVersions: 50,
    maxAgeDays: 90,
  );

  /// How many automatic versions each file keeps.
  final int maxVersions;

  /// How many days an automatic version is kept.
  final int maxAgeDays;

  factory VersionPolicy.fromJson(Map<String, dynamic> json) => VersionPolicy(
    maxVersions: (json['maxVersions'] as num?)?.toInt() ?? fallback.maxVersions,
    maxAgeDays: (json['maxAgeDays'] as num?)?.toInt() ?? fallback.maxAgeDays,
  );

  /// A copy with [maxVersions] or [maxAgeDays] replaced.
  VersionPolicy copyWith({int? maxVersions, int? maxAgeDays}) => VersionPolicy(
    maxVersions: maxVersions ?? this.maxVersions,
    maxAgeDays: maxAgeDays ?? this.maxAgeDays,
  );

  Map<String, dynamic> toJson() => {
    'maxVersions': maxVersions,
    'maxAgeDays': maxAgeDays,
  };

  @override
  bool operator ==(Object other) =>
      other is VersionPolicy &&
      other.maxVersions == maxVersions &&
      other.maxAgeDays == maxAgeDays;

  @override
  int get hashCode => Object.hash(maxVersions, maxAgeDays);
}

/// A count of versions: what a folder's use, or what a retention removes.
class VersionUsage {
  const VersionUsage({
    required this.files,
    required this.versions,
    required this.bytes,
    this.deletedFiles = 0,
  });

  /// How many files the versions belong to.
  final int files;

  /// How many versions.
  final int versions;

  /// Their size on disk.
  final int bytes;

  /// How many of [files] are deleted for good, so a removal takes their
  /// whole history. Only a removal counts them.
  final int deletedFiles;

  factory VersionUsage.fromJson(Map<String, dynamic> json) => VersionUsage(
    files: (json['files'] as num?)?.toInt() ?? 0,
    versions: (json['versions'] as num?)?.toInt() ?? 0,
    bytes: (json['bytes'] as num?)?.toInt() ?? 0,
    deletedFiles: (json['deletedFiles'] as num?)?.toInt() ?? 0,
  );
}

Map<String, dynamic> _map(Object? value) =>
    value is Map<String, dynamic> ? value : const {};
