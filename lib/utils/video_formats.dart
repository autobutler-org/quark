/// The video containers whose refusal the video viewer explains by format.
///
/// No browser opens these, and phones open few of them: the old home-video
/// formats (WMV/ASF, AVI, MPEG-PS, FLV, 3GP/3G2) and two newer containers
/// (MOV, MKV) browsers open only for some codecs (#6089). The viewer still
/// tries to play each one, since the desktop app plays most of them; this
/// list only picks the sentence shown when playback fails, so a refused file
/// names its format and what to do next rather than leaving a black player
/// or a generic error.
class VideoFormats {
  VideoFormats._();

  /// Extensions, lowercase with the dot, that fail with
  /// `Errors.unsupportedVideoFormat`.
  static const Set<String> formatRefusals = {
    '.wmv',
    '.asf',
    '.avi',
    '.mpg',
    '.mpeg',
    '.flv',
    '.3gp',
    '.3g2',
    '.mov',
    '.mkv',
  };

  /// Whether a file named [name] is in [formatRefusals], in any case.
  static bool refusedByFormat(String name) {
    final lower = name.toLowerCase();
    return formatRefusals.any(lower.endsWith);
  }
}
