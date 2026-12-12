// cspell:ignore gcode toolpath
import 'package:quark_widgets/quark_widgets.dart' show QuarkGcodeLimits;

/// Tuning values for the G-code toolpath viewer (#3229).
class GcodeViewerConfig {
  GcodeViewerConfig._();

  /// How much of the file one ranged read asks for. Only one chunk is held
  /// at a time, so a 200 MB file costs this much of its text, plus the
  /// moves kept from it.
  static const int chunkBytes = 1024 * 1024;

  /// How much of a chunk is parsed before the viewer yields to the UI, so a
  /// large file never holds a frame for long.
  static const int sliceBytes = 64 * 1024;

  /// The most of a file read. A larger file shows its lower layers and says
  /// it was cut short.
  static const int maxBytes = 256 * 1024 * 1024;

  /// The most moves kept: about 32 MB of toolpath, whatever the file's size.
  /// A file with more shows its lower layers and says it was cut short.
  static const int maxSegments = 2000000;

  /// [maxSegments] as the parser takes it.
  static const QuarkGcodeLimits limits = QuarkGcodeLimits(
    maxSegments: maxSegments,
  );
}
