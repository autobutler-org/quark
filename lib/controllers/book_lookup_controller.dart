import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/models/book_lookup_models.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/book_lookup_service.dart';
import 'package:quark/utils/book_lookup_normalize.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Function signature for looking up a word on the Quark.
typedef BookLookupFn =
    Future<BookLookupResponseData> Function({
      required String word,
      String? lang,
    });

/// Function signature for listing installed dictionary packs on the Quark.
typedef BookLookupListInstalledFn = Future<List<BookLookupPack>> Function();

/// Coordinates in-reader dictionary lookup state for both the EPUB and PDF
/// readers (#4879).
///
/// Handles query cleanup, language fallback resolution (manual pick -> book
/// metadata language -> device locale -> sole installed pack -> English),
/// deferred loading spinner display so fast LAN lookups avoid visual flicker,
/// an in-memory session cache for recent lookups, and disposal-safe request
/// cancellation.
class BookLookupController extends ChangeNotifier {
  /// Creates a lookup controller with injectable dependencies for tests.
  BookLookupController({
    BookLookupFn? lookup,
    BookLookupListInstalledFn? listInstalled,
    bool Function()? isAdmin,
    String Function()? deviceLanguageCode,
    Duration spinnerDelay = defaultSpinnerDelay,
  }) : _lookup = lookup ?? BookLookupService.lookup,
       _listInstalled = listInstalled ?? BookLookupService.listInstalled,
       _isAdmin = isAdmin ?? _defaultIsAdmin,
       _deviceLanguageCode = deviceLanguageCode ?? _defaultDeviceLanguageCode,
       _spinnerDelay = spinnerDelay;

  /// Delay before showing the loading spinner so 5–20 ms LAN lookups appear
  /// without a brief flash.
  static const Duration defaultSpinnerDelay = Duration(milliseconds: 150);

  /// Maximum recent lookups retained in memory for the current reading session.
  static const int maxSessionCacheEntries = 64;

  final BookLookupFn _lookup;
  final BookLookupListInstalledFn _listInstalled;
  final bool Function() _isAdmin;
  final String Function() _deviceLanguageCode;
  final Duration _spinnerDelay;

  final Map<String, BookLookupResponseData> _sessionCache = {};

  bool _isOpen = false;
  bool _isLoading = false;
  bool _showSpinner = false;
  bool _expanded = false;
  String _query = '';
  String _activeLang = 'en';
  String _preferredLang = '';
  BookLookupResponseData? _result;
  Object? _error;
  List<String> _installedLanguages = const [];
  bool _disposed = false;
  int _requestSeq = 0;
  Timer? _spinnerTimer;

  static bool _defaultIsAdmin() => AppSettings.instance.isAdmin.value;

  static String _defaultDeviceLanguageCode() =>
      PlatformDispatcher.instance.locale.languageCode;

  /// Whether the lookup sheet is currently open over the reader.
  bool get isOpen => _isOpen;

  /// Whether a lookup request is in flight.
  bool get isLoading => _isLoading;

  /// Whether the loading spinner should be shown (deferred by [_spinnerDelay]).
  bool get showSpinner => _isLoading && _showSpinner;

  /// Whether the sheet is expanded via **More**.
  bool get expanded => _expanded;

  /// The cleaned word or short phrase currently being looked up.
  String get query => _query;

  /// Active language pack code (for example `en`, `es`).
  String get activeLang => _activeLang;

  /// Plain-English display name of [activeLang].
  String get activeLanguageName => bookLookupLanguageName(_activeLang);

  /// Latest lookup response, or null while loading or on error.
  BookLookupResponseData? get result => _result;

  /// Error thrown by the last failed lookup, or null.
  Object? get error => _error;

  /// Language codes currently installed on the Quark.
  List<String> get installedLanguages => _installedLanguages;

  /// Language switch chips for the sheet header.
  List<BookLookupLanguageOption> get languageOptions => [
    for (final code in _installedLanguages)
      BookLookupLanguageOption(code: code, label: code.toUpperCase()),
  ];

  /// Whether the signed-in reader is a Quark admin who can open Settings to
  /// install packs.
  bool get isAdminUser => _isAdmin();

  /// Plain-words instructions for the missing-pack state.
  String get missingPackInstructions => bookLookupMissingPackInstructions(
    languageName: activeLanguageName,
    isAdmin: isAdminUser,
  );

  /// Opens the lookup sheet for [rawSelection], resolving the language from
  /// the reader's last manual pick, [bookLanguage], device locale, or installed
  /// packs.
  Future<void> openLookup(String rawSelection, {String? bookLanguage}) async {
    final cleaned = cleanBookLookupSelection(rawSelection);
    if (cleaned.isEmpty) return;

    final resolvedLang = _resolveInitialLang(bookLanguage);
    _isOpen = true;
    _query = cleaned;
    _activeLang = resolvedLang;
    _expanded = false;
    _error = null;
    await _runLookup(cleaned, resolvedLang);
  }

  /// Switches the active lookup to another installed language [lang] and
  /// remembers that choice for the rest of this reading session.
  Future<void> selectLanguage(String lang) async {
    final normalized = normalizeBookLookupLang(lang);
    if (normalized.isEmpty || _query.isEmpty) return;
    _preferredLang = normalized;
    _activeLang = normalized;
    _expanded = false;
    _error = null;
    await _runLookup(_query, normalized);
  }

  /// Toggles between compact (first 2–3 senses) and expanded view.
  void toggleExpanded() {
    if (_disposed) return;
    _expanded = !_expanded;
    notifyListeners();
  }

  /// Retries the last lookup after an error.
  Future<void> retry() async {
    if (_query.isEmpty) return;
    _error = null;
    await _runLookup(_query, _activeLang, bypassCache: true);
  }

  /// Closes the lookup sheet and cancels any in-flight request.
  void close() {
    if (!_isOpen && !_isLoading) return;
    _requestSeq++;
    _cancelSpinnerTimer();
    _isOpen = false;
    _isLoading = false;
    _showSpinner = false;
    _expanded = false;
    _error = null;
    if (!_disposed) notifyListeners();
  }

  /// Refreshes the list of installed dictionary packs in the background (for
  /// example after receiving a `dictionary_packs_changed` event).
  Future<void> refreshInstalledPacks() async {
    try {
      final packs = await _listInstalled();
      if (_disposed) return;
      _installedLanguages = [for (final p in packs) p.id];
      _sessionCache.clear();
      notifyListeners();
    } catch (_) {
      // Non-fatal; lookup responses also carry installedLanguages.
    }
  }

  String _resolveInitialLang(String? bookLanguage) {
    if (_preferredLang.isNotEmpty) return _preferredLang;
    final fromBook = normalizeBookLookupLang(bookLanguage);
    if (fromBook.isNotEmpty) return fromBook;
    final fromDevice = normalizeBookLookupLang(_deviceLanguageCode());
    if (fromDevice.isNotEmpty) return fromDevice;
    if (_installedLanguages.length == 1) return _installedLanguages.first;
    return 'en';
  }

  String _cacheKey(String word, String lang) =>
      '${lang.toLowerCase()}\u0000${word.toLowerCase()}';

  Future<void> _runLookup(
    String word,
    String lang, {
    bool bypassCache = false,
  }) async {
    final key = _cacheKey(word, lang);
    if (!bypassCache && _sessionCache.containsKey(key)) {
      _requestSeq++;
      _cancelSpinnerTimer();
      final cached = _sessionCache[key]!;
      _result = cached;
      if (cached.lang.isNotEmpty) _activeLang = cached.lang;
      if (cached.installedLanguages.isNotEmpty) {
        _installedLanguages = cached.installedLanguages;
      }
      _isLoading = false;
      _showSpinner = false;
      _error = null;
      if (!_disposed) notifyListeners();
      return;
    }

    final seq = ++_requestSeq;
    _isLoading = true;
    _showSpinner = false;
    _error = null;
    _cancelSpinnerTimer();
    if (_spinnerDelay == Duration.zero) {
      _showSpinner = true;
    } else {
      _spinnerTimer = Timer(_spinnerDelay, () {
        if (_disposed || seq != _requestSeq || !_isLoading) return;
        _showSpinner = true;
        notifyListeners();
      });
    }
    if (!_disposed) notifyListeners();

    try {
      final response = await _lookup(word: word, lang: lang);
      if (_disposed || seq != _requestSeq) return;
      _cancelSpinnerTimer();
      _isLoading = false;
      _showSpinner = false;
      _result = response;
      if (response.lang.isNotEmpty) _activeLang = response.lang;
      _installedLanguages = response.installedLanguages;
      _storeCache(key, response);
      notifyListeners();
    } catch (e) {
      if (_disposed || seq != _requestSeq) return;
      _cancelSpinnerTimer();
      _isLoading = false;
      _showSpinner = false;
      _result = null;
      _error = e;
      notifyListeners();
    }
  }

  void _storeCache(String key, BookLookupResponseData value) {
    if (_sessionCache.length >= maxSessionCacheEntries &&
        !_sessionCache.containsKey(key)) {
      _sessionCache.remove(_sessionCache.keys.first);
    }
    _sessionCache[key] = value;
  }

  void _cancelSpinnerTimer() {
    _spinnerTimer?.cancel();
    _spinnerTimer = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _requestSeq++;
    _cancelSpinnerTimer();
    super.dispose();
  }
}
