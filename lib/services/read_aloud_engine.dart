import 'package:flutter/foundation.dart';
import 'package:quark/services/read_aloud_engine_io.dart'
    if (dart.library.js_interop) 'package:quark/services/read_aloud_engine_web.dart';

/// One on-device voice reported by the platform's speech synthesizer (#4912).
@immutable
class ReadAloudVoice {
  /// Creates an on-device voice descriptor.
  const ReadAloudVoice({
    required this.id,
    required this.name,
    required this.locale,
    this.isEnhanced = false,
    this.quality = 0,
    this.platformParams,
  });

  /// Stable device-local identifier for this voice.
  final String id;

  /// Raw voice name reported by the platform.
  final String name;

  /// BCP-47 locale tag such as `en-US` or `en-GB`.
  final String locale;

  /// Whether the platform marks this voice as Enhanced or Premium quality.
  final bool isEnhanced;

  /// Higher numbers indicate higher platform-reported voice quality.
  final int quality;

  /// Optional platform-specific voice map passed back to `flutter_tts`.
  final Map<String, String>? platformParams;

  /// Normalized primary language subtag (for example `en` from `en-GB` or
  /// `en_US`).
  String get primaryLanguage => normalizePrimaryLanguage(locale);

  /// Plain human-readable name shown in the voice picker.
  String get displayName {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return locale;
    final lower = trimmed.toLowerCase();
    if (isEnhanced &&
        !lower.contains('enhanced') &&
        !lower.contains('premium')) {
      return '$trimmed (Enhanced)';
    }
    return trimmed;
  }

  /// Extracts the lowercased primary language subtag from a BCP-47 tag such as
  /// `en-GB`, `en_US`, or `fr`.
  static String normalizePrimaryLanguage(String tag) {
    final trimmed = tag.trim().toLowerCase().replaceAll('_', '-');
    if (trimmed.isEmpty) return '';
    return trimmed.split('-').first;
  }

  /// Normalizes a full BCP-47 locale tag to lowercase hyphen-separated form.
  static String normalizeLocale(String tag) =>
      tag.trim().toLowerCase().replaceAll('_', '-');

  @override
  bool operator ==(Object other) =>
      other is ReadAloudVoice &&
      other.id == id &&
      other.name == name &&
      other.locale == locale &&
      other.isEnhanced == isEnhanced &&
      other.quality == quality;

  @override
  int get hashCode => Object.hash(id, name, locale, isEnhanced, quality);
}

/// One UTF-16 word boundary `[start, end)` emitted by a [ReadAloudEngine] for
/// the active utterance.
@immutable
class ReadAloudWordBoundary {
  /// Creates a word boundary covering `[start, end)` in the spoken string.
  const ReadAloudWordBoundary({required this.start, required this.end});

  /// Inclusive UTF-16 start offset inside the spoken utterance.
  final int start;

  /// Exclusive UTF-16 end offset inside the spoken utterance.
  final int end;

  @override
  bool operator ==(Object other) =>
      other is ReadAloudWordBoundary &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(start, end);
}

/// Pure-Dart voice filtering and selection helpers enforcing on-device voices
/// only and language-matched defaults (#4912).
abstract final class ReadAloudVoiceSelection {
  /// Filters raw `flutter_tts` voice entries to strictly offline/local voices.
  ///
  /// On Android, any voice with `network_required == true` (from
  /// `Voice.isRequiresNetworkConnection()`) is excluded so book text never
  /// leaves the device. On iOS, all `AVSpeechSynthesisVoice` entries are
  /// synthesized on-device.
  static List<ReadAloudVoice> parsePlatformVoices(
    Iterable<Object?> rawVoices, {
    required bool isAndroid,
  }) {
    final result = <ReadAloudVoice>[];
    final seenIds = <String>{};
    for (final raw in rawVoices) {
      if (raw is! Map) continue;
      if (isAndroid && _isNetworkRequired(raw['network_required'])) continue;

      final name = (raw['name']?.toString() ?? '').trim();
      final locale = (raw['locale']?.toString() ?? '').trim();
      final identifier = (raw['identifier']?.toString() ?? '').trim();
      if (name.isEmpty && identifier.isEmpty) continue;

      final id = identifier.isNotEmpty ? identifier : '$locale::$name';
      if (!seenIds.add(id)) continue;

      final qualityRaw = raw['quality']?.toString().toLowerCase() ?? '';
      final qualityScore = _parseQualityScore(qualityRaw);
      final lowerId = identifier.toLowerCase();
      final lowerName = name.toLowerCase();
      final isEnhanced =
          qualityScore >= 400 ||
          lowerId.contains('enhanced') ||
          lowerId.contains('premium') ||
          lowerName.contains('enhanced') ||
          lowerName.contains('premium');

      final params = <String, String>{
        if (name.isNotEmpty) 'name': name,
        if (locale.isNotEmpty) 'locale': locale,
        if (identifier.isNotEmpty) 'identifier': identifier,
      };
      result.add(
        ReadAloudVoice(
          id: id,
          name: name.isNotEmpty ? name : identifier,
          locale: locale,
          isEnhanced: isEnhanced,
          quality: qualityScore,
          platformParams: params,
        ),
      );
    }
    return sortByQuality(result);
  }

  /// Sorts voices with higher-quality / Enhanced voices first, then
  /// alphabetically by display name.
  static List<ReadAloudVoice> sortByQuality(Iterable<ReadAloudVoice> voices) {
    final list = voices.toList();
    list.sort((a, b) {
      if (a.isEnhanced != b.isEnhanced) return a.isEnhanced ? -1 : 1;
      if (a.quality != b.quality) return b.quality.compareTo(a.quality);
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
    return List.unmodifiable(list);
  }

  /// Filters [voices] to those matching [languageTag]'s primary language, or
  /// returns all [voices] when [languageTag] is empty or has no local match.
  static List<ReadAloudVoice> filterForLanguage(
    List<ReadAloudVoice> voices,
    String languageTag,
  ) {
    final targetPrimary = ReadAloudVoice.normalizePrimaryLanguage(languageTag);
    if (targetPrimary.isEmpty) return voices;
    final matched = [
      for (final voice in voices)
        if (voice.primaryLanguage == targetPrimary) voice,
    ];
    return matched.isEmpty ? voices : matched;
  }

  /// Picks the best available on-device voice for [bookLanguage] (falling back
  /// to [deviceLocale]), honoring [preferredVoiceId] when still installed.
  static ReadAloudVoice? selectBestVoice(
    List<ReadAloudVoice> voices, {
    required String bookLanguage,
    required String deviceLocale,
    String? preferredVoiceId,
  }) {
    if (voices.isEmpty) return null;
    if (preferredVoiceId != null && preferredVoiceId.isNotEmpty) {
      for (final voice in voices) {
        if (voice.id == preferredVoiceId) return voice;
      }
    }

    final sorted = sortByQuality(voices);
    final preferredTag = bookLanguage.trim().isNotEmpty
        ? bookLanguage
        : deviceLocale;
    final exactLocale = ReadAloudVoice.normalizeLocale(preferredTag);
    final primary = ReadAloudVoice.normalizePrimaryLanguage(preferredTag);

    if (exactLocale.isNotEmpty) {
      for (final voice in sorted) {
        if (ReadAloudVoice.normalizeLocale(voice.locale) == exactLocale) {
          return voice;
        }
      }
    }
    if (primary.isNotEmpty) {
      for (final voice in sorted) {
        if (voice.primaryLanguage == primary) return voice;
      }
    }

    final devicePrimary = ReadAloudVoice.normalizePrimaryLanguage(deviceLocale);
    if (devicePrimary.isNotEmpty) {
      for (final voice in sorted) {
        if (voice.primaryLanguage == devicePrimary) return voice;
      }
    }
    return sorted.first;
  }

  /// Estimates the length of the word starting at [charIndex] in [text] when a
  /// browser `SpeechSynthesisEvent` omits `charLength` (reports `0`).
  static int fallbackWordLengthAt(String text, int charIndex) {
    if (charIndex < 0 || charIndex >= text.length) return 0;
    var end = charIndex;
    while (end < text.length) {
      final unit = text.codeUnitAt(end);
      if (unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D) {
        break;
      }
      end++;
    }
    while (end > charIndex + 1 &&
        _isTrailingWordPunct(text.codeUnitAt(end - 1))) {
      end--;
    }
    return end - charIndex;
  }

  static bool _isTrailingWordPunct(int unit) =>
      unit == 0x2E || // .
      unit == 0x2C || // ,
      unit == 0x3B || // ;
      unit == 0x3A || // :
      unit == 0x21 || // !
      unit == 0x3F || // ?
      unit == 0x22 || // "
      unit == 0x27 || // '
      unit == 0x29 || // )
      unit == 0x5D || // ]
      unit == 0x201D || // ”
      unit == 0x2019 || // ’
      unit == 0x2026 || // …
      unit == 0x060C || // ،
      unit == 0x061B || // ؛
      unit == 0x061F; // ؟

  static bool _isNetworkRequired(Object? value) => switch (value) {
    true => true,
    int n => n != 0,
    String s => s.trim().toLowerCase() == 'true' || s.trim() == '1',
    _ => false,
  };

  static int _parseQualityScore(String raw) {
    if (raw.isEmpty) return 0;
    final parsed = int.tryParse(raw);
    if (parsed != null) return parsed;
    if (raw.contains('very_high') || raw.contains('premium')) return 500;
    if (raw.contains('high') || raw.contains('enhanced')) return 400;
    if (raw.contains('normal') || raw.contains('default')) return 300;
    if (raw.contains('low')) return 200;
    return 0;
  }
}

/// Platform speech engine for Read Aloud (#4912): wraps `flutter_tts` on iOS
/// and Android and `window.speechSynthesis` (local voices only) via
/// `package:web` on Web; unsupported on Linux so the button stays hidden.
abstract class ReadAloudEngine {
  /// Creates the engine for the current platform via [create].
  factory ReadAloudEngine() => create();

  /// Factory swapped by tests so headless suites never invoke platform TTS.
  @visibleForTesting
  static ReadAloudEngine Function() create = createReadAloudEngine;

  /// Whether this platform supports on-device Read Aloud at all (false on
  /// Linux).
  bool get isSupported;

  /// Returns all strictly on-device (offline/local) voices available right now.
  Future<List<ReadAloudVoice>> getLocalVoices();

  /// Speaks [text] at linear [speed] (`0.5x`–`3.0x`) using [voice] (or the
  /// platform's default local voice when null). Stops any prior utterance.
  Future<void> speak(
    String text, {
    required double speed,
    ReadAloudVoice? voice,
  });

  /// Immediately stops any active utterance without emitting a completion
  /// event.
  Future<void> stop();

  /// Emits UTF-16 word boundaries `[start, end)` inside the active utterance
  /// when the OS/voice reports them.
  Stream<ReadAloudWordBoundary> get wordBoundaries;

  /// Emits once when the current utterance finishes speaking naturally.
  Stream<void> get completions;

  /// Emits platform synthesis errors for the active utterance.
  Stream<Object> get errors;

  /// Releases resources and stops playback. Cannot be used afterwards.
  void dispose();
}
