import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/voice_memo_name.dart';

/// #4930: a voice memo is named with the date and time it was recorded.
void main() {
  test('names the memo with the date and time, padded', () {
    expect(
      voiceMemoName(DateTime(2026, 1, 2, 3, 4, 5), 'm4a'),
      'Voice memo 2026-01-02 03-04-05.m4a',
    );
  });

  test('keeps the extension it is given and no colons', () {
    final name = voiceMemoName(DateTime(2026, 12, 16, 23, 59, 59), 'wav');

    expect(name, 'Voice memo 2026-12-16 23-59-59.wav');
    expect(name, isNot(contains(':')));
  });
}
