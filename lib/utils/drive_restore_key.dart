import 'package:quark/utils/recovery_phrase.dart';

final Set<String> _words = recoveryWords.toSet();

/// A Backup Key as someone is typing it: the 16 words that open a backup
/// drive on a replacement Quark, drawn from [recoveryWords].
///
/// The check is a convenience so a typo is caught before the Quark is asked.
/// The Quark checks the key itself.
class DriveRestoreKey {
  /// Reads [typed], splitting on any white space and ignoring capitals.
  DriveRestoreKey(String typed)
    : words = [
        for (final word in typed.trim().toLowerCase().split(RegExp(r'\s+')))
          if (word.isNotEmpty) word,
      ];

  /// The words typed so far, lowercased.
  final List<String> words;

  /// The typed words that are not in the word list, in order, once each.
  List<String> get unknownWords => {
    for (final word in words)
      if (!_words.contains(word)) word,
  }.toList();

  /// Whether this is a whole key: [recoveryPhraseWords] words, all known.
  bool get isComplete =>
      words.length == recoveryPhraseWords && unknownWords.isEmpty;

  /// The key as the Quark reads it: the words joined by single spaces.
  String get normalized => words.join(' ');
}
