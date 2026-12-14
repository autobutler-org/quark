/// A count of saved versions, as a `VersionRetentionPanel` describes them:
/// what a folder's versions use, or what a retention change removes.
///
/// The caller formats [sizeLabel], so the package needs no byte formatter of
/// its own.
class VersionRetentionUsage {
  /// Creates a count of [versions] across [files], taking [sizeLabel].
  const VersionRetentionUsage({
    required this.files,
    required this.versions,
    required this.sizeLabel,
    this.deletedFiles = 0,
  });

  /// How many files the versions belong to.
  final int files;

  /// How many versions.
  final int versions;

  /// Their size on disk, already formatted: `12 MB`.
  final String sizeLabel;

  /// How many of [files] are deleted for good, so a removal takes their
  /// whole history, named versions included. Zero for a folder's usage.
  final int deletedFiles;
}
