import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show FontWeight;
import 'package:quark/utils/reader_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// How a person likes their books to look (#4853), kept on this device for
/// each account through `AppSettings.readerSettings` and never sent to the
/// Quark.
///
/// Each field holds the value chosen, not a position in a
/// [ReaderConfig] table, so a table that gains or loses steps still reads
/// what was stored; a value off the table snaps to its nearest step.
///
/// To add a setting: give [ReaderConfig] its default (and steps, if it has
/// them), add a field here with that default, a line in [fromJson], [toJson],
/// [copyWith], `==` and [hashCode], and map it in [bookReaderStyleFor]. A
/// stored value written before the field existed reads as its default.
///
/// ```dart
/// final bigger = settings.copyWith(textSize: ReaderConfig.textSizes.last);
/// ```
@immutable
class ReaderSettings {
  /// Creates reader settings; anything left out takes its default.
  const ReaderSettings({
    this.textSize = ReaderConfig.defaultTextSize,
    this.weight = ReaderConfig.defaultWeight,
  });

  /// The settings a book opens with before the reader picks anything: the
  /// defaults, with the text size scaled by the device's own text size
  /// [systemTextScale] and snapped to the nearest step.
  factory ReaderSettings.startingAt(double systemTextScale) => ReaderSettings(
    textSize:
        ReaderConfig.textSizes[nearestStep(
          ReaderConfig.textSizes,
          ReaderConfig.defaultTextSize * systemTextScale,
        )],
  );

  /// Reads settings stored by [toJson]. A missing or unreadable field takes
  /// its default.
  factory ReaderSettings.fromJson(Map<String, Object?> json) {
    final size = json['textSize'];
    final weight = json['weight'];
    return ReaderSettings(
      textSize: size is num
          ? ReaderConfig.textSizes[nearestStep(
              ReaderConfig.textSizes,
              size.toDouble(),
            )]
          : ReaderConfig.defaultTextSize,
      weight: weight is num
          ? ReaderConfig.weights[nearestStep(_weightValues, weight.toDouble())]
          : ReaderConfig.defaultWeight,
    );
  }

  static final _weightValues = [
    for (final weight in ReaderConfig.weights) weight.value.toDouble(),
  ];

  /// The body text size in logical pixels.
  final double textSize;

  /// The body text weight, one of [ReaderConfig.weights].
  final FontWeight weight;

  /// The index in [ReaderConfig.textSizes] nearest [textSize].
  int get textSizeStep => nearestStep(ReaderConfig.textSizes, textSize);

  /// The index in [ReaderConfig.weights] nearest [weight].
  int get weightStep => nearestStep(_weightValues, weight.value.toDouble());

  /// The settings as a JSON object for storage.
  Map<String, Object> toJson() => {
    'textSize': textSize,
    'weight': weight.value,
  };

  /// A copy with the given fields replaced.
  ReaderSettings copyWith({double? textSize, FontWeight? weight}) =>
      ReaderSettings(
        textSize: textSize ?? this.textSize,
        weight: weight ?? this.weight,
      );

  @override
  bool operator ==(Object other) =>
      other is ReaderSettings &&
      other.textSize == textSize &&
      other.weight == weight;

  @override
  int get hashCode => Object.hash(textSize, weight);

  /// The index of the value in [steps] nearest [value]; the lower one on a
  /// tie.
  static int nearestStep(List<double> steps, double value) {
    var best = 0;
    for (var i = 1; i < steps.length; i++) {
      if ((steps[i] - value).abs() < (steps[best] - value).abs()) best = i;
    }
    return best;
  }
}

/// The page style `QuarkBookView` draws with for [settings].
BookReaderStyle bookReaderStyleFor(ReaderSettings settings) =>
    BookReaderStyle(fontSize: settings.textSize, fontWeight: settings.weight);
