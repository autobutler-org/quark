import 'package:flutter/painting.dart' show FontWeight;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/reader_settings.dart';
import 'package:quark/utils/reader_config.dart';

/// #4853: the reader's settings, their steps, what they read back from
/// storage, and the page style they map to.
void main() {
  test('the size table has at least twelve steps up to large print', () {
    expect(ReaderConfig.textSizes.length, greaterThanOrEqualTo(12));
    expect(ReaderConfig.textSizes.last, greaterThanOrEqualTo(48));
    expect(ReaderConfig.textSizes, contains(ReaderConfig.defaultTextSize));
    expect(ReaderConfig.weights, contains(ReaderConfig.defaultWeight));
  });

  test('the first size follows the device text size', () {
    expect(ReaderSettings.startingAt(1).textSize, ReaderConfig.defaultTextSize);
    expect(ReaderSettings.startingAt(1.5).textSize, 30);
    expect(ReaderSettings.startingAt(10).textSize, ReaderConfig.textSizes.last);
    expect(ReaderSettings.startingAt(0.1).textSize, ReaderConfig.textSizes[0]);
  });

  test('reads back what it stores', () {
    const settings = ReaderSettings(textSize: 43, weight: FontWeight.w700);
    expect(ReaderSettings.fromJson(settings.toJson()), settings);
    expect(settings.textSizeStep, ReaderConfig.textSizes.indexOf(43));
    expect(settings.weightStep, 3);
  });

  test('a missing or unknown value takes its default or nearest step', () {
    expect(ReaderSettings.fromJson(const {}), const ReaderSettings());
    expect(
      ReaderSettings.fromJson(const {'textSize': 'big', 'weight': 650}),
      const ReaderSettings(weight: FontWeight.w600),
    );
    expect(ReaderSettings.fromJson(const {'textSize': 500}).textSize, 54);
  });

  test('maps to the page style', () {
    final style = bookReaderStyleFor(
      const ReaderSettings(textSize: 27, weight: FontWeight.w500),
    );
    expect(style.fontSize, 27);
    expect(style.fontWeight, FontWeight.w500);
  });
}
