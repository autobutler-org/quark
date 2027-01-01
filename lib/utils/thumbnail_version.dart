/// The version of a Quark photo's thumbnail as the thumbnail URL's `v` names
/// it (#4217): the photo's [mtimeSeconds] and its saved [rotationQuarters]
/// joined by a dot, as in `1700000000.1`. A Live Photo showing a key photo
/// adds its [keyFrame] version, as in `1700000000.1.k9f2c` (#4159), and a
/// camera RAW photo with a saved development recipe adds its [rawDevelop]
/// version, as in `1700000000.1.r8f3c2a1b` (#6028).
///
/// A URL whose `v` is the current version is served as immutable, so the
/// browser and the native store keep it without asking again. A rotation, a
/// new key photo, a saved RAW recipe or a new file changes the version, and
/// with it the URL. Null when the mtime is unknown (0), leaving the URL
/// unversioned and revalidated as before.
String? thumbnailVersion(
  int mtimeSeconds,
  int rotationQuarters, {
  String? keyFrame,
  String? rawDevelop,
}) {
  if (mtimeSeconds <= 0) return null;
  final buffer = StringBuffer('$mtimeSeconds.$rotationQuarters');
  if (keyFrame != null && keyFrame.isNotEmpty) {
    buffer.write('.k$keyFrame');
  }
  if (rawDevelop != null && rawDevelop.isNotEmpty) {
    buffer.write('.r$rawDevelop');
  }
  return buffer.toString();
}

/// [url] with `v` set to [version], or [url] itself when [version] is null.
Uri withThumbnailVersion(Uri url, String? version) => version == null
    ? url
    : url.replace(queryParameters: {...url.queryParameters, 'v': version});
