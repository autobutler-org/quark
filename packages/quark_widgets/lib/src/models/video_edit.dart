import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Which panel is open in [VideoEditControls] (#4210).
enum VideoEditTool {
  /// Turn left/right and flip sideways or upside down.
  rotate('Rotate & Flip'),

  /// Aspect presets and drag-to-frame crop.
  crop('Crop'),

  /// Brightness, contrast, color, and warmth sliders.
  color('Color');

  const VideoEditTool(this.label);

  /// Plain-language tab label.
  final String label;
}

/// Crop aspect presets offered in the video editor, matching photos (#4210).
enum VideoCropAspect {
  /// Any rectangle the user drags.
  free('Free', null),

  /// Keeps the video's current oriented shape.
  original('Original', null),

  /// Equal width and height.
  square('Square (1:1)', 1.0),

  /// Classic 4:3 frame.
  fourThree('4:3', 4 / 3),

  /// Standard 3:2 photo frame.
  threeTwo('3:2', 3 / 2),

  /// Widescreen 16:9 frame.
  sixteenNine('16:9', 16 / 9),

  /// Vertical 9:16 phone frame.
  nineSixteen('9:16', 9 / 16);

  const VideoCropAspect(this.label, this.ratio);

  /// Plain-language chip label.
  final String label;

  /// Fixed width/height ratio, or null for [free] and [original].
  final double? ratio;

  /// Resolves the target width/height ratio given the oriented video's
  /// [sourceAspectRatio], or null when [free].
  double? resolvedRatio(double sourceAspectRatio) => switch (this) {
    VideoCropAspect.free => null,
    VideoCropAspect.original => sourceAspectRatio > 0 ? sourceAspectRatio : 1.0,
    _ => ratio,
  };
}

/// A normalized crop rectangle inside `[0, 1] x [0, 1]` of the oriented video
/// frame (#4210).
@immutable
class VideoCropRect {
  /// Creates a crop rectangle with normalized bounds.
  const VideoCropRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  /// The full, uncropped video frame.
  static const VideoCropRect full = VideoCropRect(
    left: 0,
    top: 0,
    right: 1,
    bottom: 1,
  );

  /// Minimum width or height fraction accepted by the editor and backend.
  static const double minExtent = 0.1;

  /// Left edge as a fraction of frame width, in `[0, 1)`.
  final double left;

  /// Top edge as a fraction of frame height, in `[0, 1)`.
  final double top;

  /// Right edge as a fraction of frame width, in `(0, 1]`.
  final double right;

  /// Bottom edge as a fraction of frame height, in `(0, 1]`.
  final double bottom;

  /// Normalized width in `(0, 1]`.
  double get width => (right - left).clamp(0.0, 1.0);

  /// Normalized height in `(0, 1]`.
  double get height => (bottom - top).clamp(0.0, 1.0);

  /// Whether this rectangle covers the whole frame.
  bool get isFull =>
      (left - 0).abs() < 1e-4 &&
      (top - 0).abs() < 1e-4 &&
      (right - 1).abs() < 1e-4 &&
      (bottom - 1).abs() < 1e-4;

  /// Parses a crop map from the Quark API, returning [full] when null or
  /// invalid.
  factory VideoCropRect.fromJson(Object? raw) {
    if (raw is! Map) return full;
    final l = (raw['left'] as num?)?.toDouble();
    final t = (raw['top'] as num?)?.toDouble();
    final r = (raw['right'] as num?)?.toDouble();
    final b = (raw['bottom'] as num?)?.toDouble();
    if (l == null || t == null || r == null || b == null) return full;
    if (!l.isFinite || !t.isFinite || !r.isFinite || !b.isFinite) return full;
    if (l < 0 || t < 0 || r > 1 || b > 1 || r - l < 0.05 || b - t < 0.05) {
      return full;
    }
    return VideoCropRect(left: l, top: t, right: r, bottom: b);
  }

  /// Serializes this crop for `POST /api/v0/videos/edit`.
  Map<String, double> toJson() => {
    'left': _round4(left),
    'top': _round4(top),
    'right': _round4(right),
    'bottom': _round4(bottom),
  };

  /// Returns the largest centered crop inside the frame matching [targetRatio]
  /// (width / height) for a video whose oriented aspect ratio is
  /// [sourceAspectRatio].
  static VideoCropRect centeredForAspect({
    required double targetRatio,
    required double sourceAspectRatio,
  }) {
    if (targetRatio <= 0 || sourceAspectRatio <= 0) return full;
    if ((targetRatio - sourceAspectRatio).abs() < 1e-4) return full;
    if (targetRatio > sourceAspectRatio) {
      // Wider than source: keep full width, trim top and bottom.
      final h = (sourceAspectRatio / targetRatio).clamp(minExtent, 1.0);
      final pad = (1.0 - h) / 2;
      return VideoCropRect(left: 0, top: pad, right: 1, bottom: 1 - pad);
    }
    // Taller than source: keep full height, trim left and right.
    final w = (targetRatio / sourceAspectRatio).clamp(minExtent, 1.0);
    final pad = (1.0 - w) / 2;
    return VideoCropRect(left: pad, top: 0, right: 1 - pad, bottom: 1);
  }

  @override
  bool operator ==(Object other) =>
      other is VideoCropRect &&
      (left - other.left).abs() < 1e-4 &&
      (top - other.top).abs() < 1e-4 &&
      (right - other.right).abs() < 1e-4 &&
      (bottom - other.bottom).abs() < 1e-4;

  @override
  int get hashCode =>
      Object.hash(_round4(left), _round4(top), _round4(right), _round4(bottom));
}

/// Basic per-clip color adjustments, each in `[-1, 1]` with `0` unchanged
/// (#3498, #4210).
@immutable
class VideoColorValues {
  /// Creates color adjustments, clamping each value to `[-1, 1]`.
  const VideoColorValues({
    this.exposure = 0,
    this.contrast = 0,
    this.saturation = 0,
    this.warmth = 0,
  });

  /// Unchanged color.
  static const VideoColorValues identity = VideoColorValues();

  /// Brightness / exposure shift in `[-1, 1]`.
  final double exposure;

  /// Contrast shift in `[-1, 1]`.
  final double contrast;

  /// Color saturation shift in `[-1, 1]`.
  final double saturation;

  /// Warmth (amber/blue) shift in `[-1, 1]`.
  final double warmth;

  /// Whether all four adjustments are at zero.
  bool get isIdentity =>
      exposure.abs() < 1e-4 &&
      contrast.abs() < 1e-4 &&
      saturation.abs() < 1e-4 &&
      warmth.abs() < 1e-4;

  /// Returns a copy with any provided field updated and clamped to `[-1, 1]`.
  VideoColorValues copyWith({
    double? exposure,
    double? contrast,
    double? saturation,
    double? warmth,
  }) => VideoColorValues(
    exposure: (exposure ?? this.exposure).clamp(-1.0, 1.0),
    contrast: (contrast ?? this.contrast).clamp(-1.0, 1.0),
    saturation: (saturation ?? this.saturation).clamp(-1.0, 1.0),
    warmth: (warmth ?? this.warmth).clamp(-1.0, 1.0),
  );

  /// Parses color values from JSON.
  factory VideoColorValues.fromJson(Object? raw) {
    if (raw is! Map) return identity;
    double read(String key) {
      final v = (raw[key] as num?)?.toDouble();
      if (v == null || !v.isFinite) return 0;
      return v.clamp(-1.0, 1.0);
    }

    return VideoColorValues(
      exposure: read('exposure'),
      contrast: read('contrast'),
      saturation: read('saturation'),
      warmth: read('warmth'),
    );
  }

  /// Serializes non-zero adjustments for `POST /api/v0/videos/edit`.
  Map<String, double> toJson() => {
    if (exposure.abs() >= 1e-4) 'exposure': _round4(exposure),
    if (contrast.abs() >= 1e-4) 'contrast': _round4(contrast),
    if (saturation.abs() >= 1e-4) 'saturation': _round4(saturation),
    if (warmth.abs() >= 1e-4) 'warmth': _round4(warmth),
  };

  /// Builds the 4x5 RGBA matrix for Flutter's `ColorFilter.matrix`, composing
  /// warmth, BT.709 saturation, exposure, and contrast around mid-gray.
  List<double> toColorFilterMatrix() {
    if (isIdentity) return _identityMatrix();

    // 1. Warmth: shift red warmer and blue cooler.
    final w = warmth.clamp(-1.0, 1.0);
    final warmthM = <double>[
      1 + 0.15 * w,
      0,
      0,
      0,
      0,
      0,
      1 + 0.02 * w,
      0,
      0,
      0,
      0,
      0,
      1 - 0.15 * w,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ];

    // 2. Saturation using BT.709 luminance weights.
    final sat = 1 + saturation.clamp(-1.0, 1.0);
    final inv = 1 - sat;
    final sr = inv * 0.2126;
    final sg = inv * 0.7152;
    final sb = inv * 0.0722;
    final satM = <double>[
      sr + sat,
      sg,
      sb,
      0,
      0,
      sr,
      sg + sat,
      sb,
      0,
      0,
      sr,
      sg,
      sb + sat,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ];

    // 3. Exposure: smooth EV gain in stops.
    final gain = math.pow(2.0, exposure.clamp(-1.0, 1.0) * 0.75).toDouble();
    final expM = <double>[
      gain,
      0,
      0,
      0,
      0,
      0,
      gain,
      0,
      0,
      0,
      0,
      0,
      gain,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ];

    // 4. Contrast around 127.5 (Flutter ColorFilter.matrix offsets use 0..255).
    final cf = 1 + 0.6 * contrast.clamp(-1.0, 1.0);
    final offset = 127.5 * (1 - cf);
    final conM = <double>[
      cf,
      0,
      0,
      0,
      offset,
      0,
      cf,
      0,
      0,
      offset,
      0,
      0,
      cf,
      0,
      offset,
      0,
      0,
      0,
      1,
      0,
    ];

    return _mul4x5(conM, _mul4x5(expM, _mul4x5(satM, warmthM)));
  }

  /// Formats a `[-1, 1]` slider value as `-100` to `+100` for display.
  static String formatSlider(double value) {
    final shown = (value * 100).round();
    return shown > 0 ? '+$shown' : '$shown';
  }

  @override
  bool operator ==(Object other) =>
      other is VideoColorValues &&
      (exposure - other.exposure).abs() < 1e-4 &&
      (contrast - other.contrast).abs() < 1e-4 &&
      (saturation - other.saturation).abs() < 1e-4 &&
      (warmth - other.warmth).abs() < 1e-4;

  @override
  int get hashCode => Object.hash(
    _round4(exposure),
    _round4(contrast),
    _round4(saturation),
    _round4(warmth),
  );
}

/// Non-destructive playback edits rendered over a video surface (#4210).
@immutable
class VideoPlaybackEdits {
  /// Creates playback edits.
  const VideoPlaybackEdits({
    this.rotation = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    this.crop = VideoCropRect.full,
    this.color = VideoColorValues.identity,
  });

  /// No edits applied.
  static const VideoPlaybackEdits none = VideoPlaybackEdits();

  /// Clockwise quarter-turn degrees (`0`, `90`, `180`, `270`) applied in
  /// playback. Zero when rotation is already baked into the video file.
  final int rotation;

  /// Whether the video is mirrored left-to-right.
  final bool flipHorizontal;

  /// Whether the video is mirrored top-to-bottom.
  final bool flipVertical;

  /// Normalized crop rectangle inside the oriented frame.
  final VideoCropRect crop;

  /// Color adjustments for the whole clip.
  final VideoColorValues color;

  /// Whether none of the fields alter playback.
  bool get isIdentity =>
      (rotation % 360) == 0 &&
      !flipHorizontal &&
      !flipVertical &&
      crop.isFull &&
      color.isIdentity;

  /// Returns a copy with any provided field replaced.
  VideoPlaybackEdits copyWith({
    int? rotation,
    bool? flipHorizontal,
    bool? flipVertical,
    VideoCropRect? crop,
    VideoColorValues? color,
  }) => VideoPlaybackEdits(
    rotation: ((rotation ?? this.rotation) % 360 + 360) % 360,
    flipHorizontal: flipHorizontal ?? this.flipHorizontal,
    flipVertical: flipVertical ?? this.flipVertical,
    crop: crop ?? this.crop,
    color: color ?? this.color,
  );

  /// Parses playback edits from `GET /api/v0/videos/edit`.
  factory VideoPlaybackEdits.fromJson(Object? raw) {
    if (raw is! Map) return none;
    final rot = (raw['rotation'] as num?)?.toInt() ?? 0;
    final normRot = const {0, 90, 180, 270}.contains(rot) ? rot : 0;
    return VideoPlaybackEdits(
      rotation: normRot,
      flipHorizontal: raw['flipHorizontal'] == true,
      flipVertical: raw['flipVertical'] == true,
      crop: VideoCropRect.fromJson(raw['crop']),
      color: VideoColorValues.fromJson(raw['color']),
    );
  }

  /// Serializes edits for `POST /api/v0/videos/edit`.
  Map<String, Object?> toJson() => {
    if ((rotation % 360) != 0) 'rotation': ((rotation % 360) + 360) % 360,
    if (flipHorizontal) 'flipHorizontal': true,
    if (flipVertical) 'flipVertical': true,
    if (!crop.isFull) 'crop': crop.toJson(),
    if (!color.isIdentity) 'color': color.toJson(),
  };

  @override
  bool operator ==(Object other) =>
      other is VideoPlaybackEdits &&
      (rotation % 360) == (other.rotation % 360) &&
      flipHorizontal == other.flipHorizontal &&
      flipVertical == other.flipVertical &&
      crop == other.crop &&
      color == other.color;

  @override
  int get hashCode =>
      Object.hash(rotation % 360, flipHorizontal, flipVertical, crop, color);
}

double _round4(double v) => (v * 10000).roundToDouble() / 10000;

List<double> _identityMatrix() => const [
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  0,
  1,
  0,
];

/// Multiplies two 4x5 color matrices `a * b`.
List<double> _mul4x5(List<double> a, List<double> b) {
  final out = List<double>.filled(20, 0);
  for (var r = 0; r < 4; r++) {
    final ro = r * 5;
    for (var c = 0; c < 4; c++) {
      out[ro + c] =
          a[ro + 0] * b[0 + c] +
          a[ro + 1] * b[5 + c] +
          a[ro + 2] * b[10 + c] +
          a[ro + 3] * b[15 + c];
    }
    out[ro + 4] =
        a[ro + 0] * b[4] +
        a[ro + 1] * b[9] +
        a[ro + 2] * b[14] +
        a[ro + 3] * b[19] +
        a[ro + 4];
  }
  return out;
}
