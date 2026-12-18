import 'package:flutter/foundation.dart';

import 'transcode_drop_item.dart';

/// A video format a conversion can write, as `TranscodeDialog` offers it.
@immutable
class TranscodeFormatOption {
  /// Creates the option for [format], shown as [label], along with any content
  /// converting into this format would drop.
  const TranscodeFormatOption({
    required this.format,
    required this.label,
    this.drops = const [],
    this.dropWarning,
    this.keptSummary,
  });

  /// The value the caller sends on: the file extension without the dot, such
  /// as `mov`.
  final String format;

  /// The display name on the format's chip, such as `MOV`.
  final String label;

  /// Categories of content that converting into this format will drop.
  final List<TranscodeDropItem> drops;

  /// Plain-language sentence naming what converting into this format won't
  /// keep, or null when nothing is dropped.
  final String? dropWarning;

  /// Plain-language sentence naming what converting into this format keeps, or
  /// null when nothing is dropped.
  final String? keptSummary;

  /// Whether converting into this format drops any detected content.
  bool get hasDrops =>
      drops.isNotEmpty || (dropWarning != null && dropWarning!.isNotEmpty);
}
