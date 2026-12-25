import 'dart:math';

import 'package:quark/utils/recovery_phrase.dart';

/// How many of a new Backup Recovery Key's words the setup asks back.
const int offsiteBackupKeyChecks = 3;

/// A new Backup Recovery Key (#5387): [recoveryPhraseWords] words drawn from
/// [recoveryWords] with a secure [random], 128 bits. It is made here, shown
/// once, sent to the Quark once, and kept by neither.
List<String> generateOffsiteBackupKey([Random? random]) {
  final source = random ?? Random.secure();
  return [
    for (var i = 0; i < recoveryPhraseWords; i++)
      recoveryWords[source.nextInt(recoveryWords.length)],
  ];
}

/// The zero-based positions of the [offsiteBackupKeyChecks] words the setup
/// asks back from a key of [length] words, in ascending order.
List<int> pickOffsiteBackupKeyChecks(int length, [Random? random]) {
  final positions = [for (var i = 0; i < length; i++) i]
    ..shuffle(random ?? Random.secure());
  return positions.take(offsiteBackupKeyChecks).toList()..sort();
}

/// The first of [checkIndexes] whose word in [typed] is not the one in
/// [words], as a word number from 1, or null when every one matches.
int? firstWrongOffsiteBackupKeyWord(
  List<String> words,
  List<int> checkIndexes,
  List<String> typed,
) {
  for (var i = 0; i < checkIndexes.length; i++) {
    final answer = i < typed.length ? typed[i].trim().toLowerCase() : '';
    if (answer != words[checkIndexes[i]]) return checkIndexes[i] + 1;
  }
  return null;
}
