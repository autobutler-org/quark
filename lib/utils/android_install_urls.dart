// cspell:ignore Fautobutler Fgithub Fquark

/// Permanent public distribution URLs for installing the Quark Android app
/// without Google Play (#1602, #6052).
abstract final class AndroidInstallUrls {
  /// One-tap Obtainium import redirect preconfigured with Quark's GitHub
  /// repository and universal APK filename filter.
  ///
  /// Obtainium decodes both the outer app JSON and the nested
  /// `additionalSettings` JSON string, so the regex backslash in
  /// `quark-v.*-universal\.apk$` is double-escaped (`%5C%5C%5C%5C`).
  static const String obtainium =
      'https://apps.obtainium.imranr.dev/redirect?r=obtainium://app/'
      '%7B%22id%22%3A%22org.autobutler.quark%22%2C%22url%22%3A'
      '%22https%3A%2F%2Fgithub.com%2Fautobutler-org%2Fquark%22%2C'
      '%22author%22%3A%22AutoButler%22%2C%22name%22%3A%22Quark%22%2C'
      '%22additionalSettings%22%3A%22%7B%5C%22apkFilterRegEx%5C%22%3A'
      '%5C%22quark-v.*-universal%5C%5C%5C%5C.apk%24%5C%22%7D%22%7D';

  /// Latest GitHub Release page carrying the signed universal Android APK and
  /// its SHA-256 checksums.
  static const String githubLatestRelease =
      'https://github.com/autobutler-org/quark/releases/latest';
}
