import 'package:flutter/foundation.dart';
import 'package:quark/models/settings_summary.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/connection_error.dart';

/// Drives the Settings hub's cheap summary overview and search query (#5170).
///
/// Loads `GET /api/v1/settings/summary` in one lightweight call rather than
/// fetching every section's data to draw the list. Service calls arrive as
/// injectable function parameters defaulting to the real static methods so
/// unit tests pass fakes without a mocking library.
class SettingsHubController extends ChangeNotifier {
  /// Creates a controller talking to [fetchSummary] unless overridden.
  SettingsHubController({
    Future<SettingsSummary?> Function() fetchSummary =
        SettingsService.getSummary,
  }) : _fetchSummary = fetchSummary;

  final Future<SettingsSummary?> Function() _fetchSummary;

  SettingsSummary? _summary;
  String _searchQuery = '';
  bool _isLoading = false;
  bool _disconnected = false;
  int _generation = 0;

  /// The last loaded summary, or null before the first response or when the
  /// Quark does not serve the summary endpoint.
  SettingsSummary? get summary => _summary;

  /// The current text in the Settings search field.
  String get searchQuery => _searchQuery;

  /// Whether a summary fetch is currently in flight.
  bool get isLoading => _isLoading;

  /// Whether the last summary fetch failed because the Quark was unreachable.
  bool get disconnected => _disconnected;

  /// Updates the search text and notifies listeners.
  void setSearchQuery(String query) {
    if (_searchQuery == query) return;
    _searchQuery = query;
    notifyListeners();
  }

  /// Clears cached summary data, such as when all hosts are removed.
  void clear() {
    _generation++;
    final changed = _summary != null || _isLoading || _disconnected;
    _summary = null;
    _isLoading = false;
    _disconnected = false;
    if (changed) notifyListeners();
  }

  /// Fetches the lightweight Settings summary once, keeping any previously
  /// loaded data visible while refreshing.
  Future<void> load() async {
    final gen = ++_generation;
    _isLoading = true;
    notifyListeners();
    try {
      final result = await _fetchSummary();
      if (gen != _generation) return;
      _summary = result;
      _disconnected = false;
    } catch (e) {
      if (gen != _generation) return;
      _disconnected = isQuarkUnreachableError(e);
      debugPrint('[settings_hub_controller.dart] Summary load failed: $e');
    } finally {
      if (gen == _generation) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }
}
