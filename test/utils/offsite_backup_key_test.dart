import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/offsite_backup_key.dart';
import 'package:quark/utils/recovery_phrase.dart';

/// #5387: the Backup Recovery Key the app makes and the words it asks back.
void main() {
  test('a key is 16 words of the recovery word list', () {
    final key = generateOffsiteBackupKey();

    expect(key, hasLength(recoveryPhraseWords));
    expect(key.every(recoveryWords.contains), isTrue);
  });

  test('two keys differ', () {
    expect(generateOffsiteBackupKey(), isNot(generateOffsiteBackupKey()));
  });

  test('asks three different words back, in order', () {
    for (var seed = 0; seed < 50; seed++) {
      final checks = pickOffsiteBackupKeyChecks(16, Random(seed));

      expect(checks, hasLength(offsiteBackupKeyChecks));
      expect(checks.toSet(), hasLength(offsiteBackupKeyChecks));
      expect(checks, orderedEquals([...checks]..sort()));
      expect(checks.every((i) => i >= 0 && i < 16), isTrue);
    }
  });

  test('names the first word that does not match', () {
    const words = ['able', 'about', 'above', 'absent'];

    expect(
      firstWrongOffsiteBackupKeyWord(
        words,
        [0, 2, 3],
        ['able', ' Above ', 'absent'],
      ),
      isNull,
    );
    expect(
      firstWrongOffsiteBackupKeyWord(
        words,
        [0, 2, 3],
        ['able', 'about', 'absent'],
      ),
      3,
    );
    expect(firstWrongOffsiteBackupKeyWord(words, [0, 2, 3], ['able']), 3);
  });
}
