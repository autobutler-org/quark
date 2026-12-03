/// What downloading a HEIC photo saves (#4188), chosen in Settings and kept
/// per account as `photoDownloadFormat`.
///
/// The names are what the account's settings store, so do not rename them.
enum PhotoDownloadFormat {
  /// The file as the Quark stores it, byte for byte. The default.
  original,

  /// A full-size JPEG, upright and keeping the capture date and camera, for a
  /// PC, an older phone or a web form that cannot open HEIC.
  compatible;

  /// The format stored as [name], or null for anything else.
  static PhotoDownloadFormat? parse(Object? name) =>
      values.asNameMap()[name is String ? name : null];
}
