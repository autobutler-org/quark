import 'dart:collection';

import 'package:flutter/services.dart' show rootBundle;

import 'book_hyphenation_engine.dart';
import 'book_hyphenation_language.dart';

/// Loads a UTF-8 asset file by path; defaults to [rootBundle.loadString].
typedef BookHyphenationAssetLoader = Future<String> Function(String assetPath);

/// Lazily loads and caches [BookHyphenationEngine] instances per language with
/// a bounded LRU cache so startup cost is zero and memory stays small (#4858).
class BookHyphenationRegistry {
  /// Creates a registry using [loadAsset] (defaults to
  /// [rootBundle.loadString]) and retaining at most [maxLoadedLanguages]
  /// compiled tries in memory.
  BookHyphenationRegistry({
    BookHyphenationAssetLoader? loadAsset,
    this.maxLoadedLanguages = defaultMaxLoadedLanguages,
  }) : assert(maxLoadedLanguages >= 1, 'maxLoadedLanguages must be at least 1'),
       _loadAsset = loadAsset ?? rootBundle.loadString;

  /// Process-wide shared registry for the app's book reader.
  static final BookHyphenationRegistry shared = BookHyphenationRegistry();

  /// Maximum compiled language tries retained in memory at once.
  static const int defaultMaxLoadedLanguages = 3;

  /// Maximum compiled language tries retained by this registry.
  final int maxLoadedLanguages;

  final BookHyphenationAssetLoader _loadAsset;
  final LinkedHashMap<String, BookHyphenationEngine> _loaded =
      LinkedHashMap<String, BookHyphenationEngine>();
  final Map<String, Future<BookHyphenationEngine>> _inFlight = {};

  /// Canonical language ids currently cached in memory (oldest first).
  List<String> get loadedLanguageIds => List<String>.unmodifiable(_loaded.keys);

  /// Returns a cached engine for [language], or `null` if not yet loaded.
  BookHyphenationEngine? cached(BookHyphenationLanguage language) {
    final engine = _loaded.remove(language.id);
    if (engine != null) {
      _loaded[language.id] = engine;
    }
    return engine;
  }

  /// Lazily loads [language]'s pattern assets (deduplicating concurrent loads),
  /// compiles the trie, caches it under the LRU bound, and returns it.
  Future<BookHyphenationEngine> load(BookHyphenationLanguage language) {
    final existing = cached(language);
    if (existing != null) return Future<BookHyphenationEngine>.value(existing);

    final pending = _inFlight[language.id];
    if (pending != null) return pending;

    final future = _loadLanguage(language);
    _inFlight[language.id] = future;
    return future;
  }

  /// Resolves BCP-47 [tag] (using [deviceCountryCode] for bare `"en"`) and
  /// lazily loads its engine, returning `null` when [tag] is missing or
  /// unsupported.
  Future<BookHyphenationEngine?> loadForTag(
    String? tag, {
    String? deviceCountryCode,
  }) async {
    final language = BookHyphenationLanguage.resolve(
      tag,
      deviceCountryCode: deviceCountryCode,
    );
    if (language == null) return null;
    return load(language);
  }

  /// Clears all cached language engines.
  void clear() {
    _loaded.clear();
  }

  Future<BookHyphenationEngine> _loadLanguage(
    BookHyphenationLanguage language,
  ) async {
    try {
      final patternsFuture = _loadAsset(language.patternsAsset);
      final exceptionsAsset = language.exceptionsAsset;
      final exceptionsFuture = exceptionsAsset == null
          ? Future<String?>.value(null)
          : _loadAsset(exceptionsAsset);

      final patterns = await patternsFuture;
      final exceptions = await exceptionsFuture;
      final engine = BookHyphenationEngine.parse(
        languageId: language.id,
        patternsText: patterns,
        exceptionsText: exceptions,
        leftMin: language.leftMin,
        rightMin: language.rightMin,
      );

      _loaded.remove(language.id);
      _loaded[language.id] = engine;
      while (_loaded.length > maxLoadedLanguages) {
        _loaded.remove(_loaded.keys.first);
      }
      return engine;
    } finally {
      _inFlight.remove(language.id);
    }
  }
}
