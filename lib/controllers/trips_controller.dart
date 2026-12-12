import 'package:flutter/foundation.dart';
import 'package:quark/models/trip.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/trips_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/trip_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Everything the Trips view shows and does (#4187): the trips the Quark
/// found in the account's photos, newest first, and the home they are
/// measured from, which the account confirms from a suggestion or sets by
/// hand. Hidden trips stay out of the list until [showHidden] is on.
///
/// Service calls arrive as function parameters defaulting to the real static
/// methods, so a test passes fakes without a mocking library.
class TripsController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller talking to the real services unless overridden.
  TripsController({
    Future<TripsOverview> Function() getTrips = TripsService.getTrips,
    Future<void> Function(TripHome home) setHome = TripsService.setHome,
    Uri Function(String filePath, {String? serial, String? size}) thumbnailUrl =
        FilesService.constructThumbnailUrl,
  }) : _getTrips = getTrips,
       _setHome = setHome,
       _thumbnailUrl = thumbnailUrl;

  final Future<TripsOverview> Function() _getTrips;
  final Future<void> Function(TripHome home) _setHome;
  final Uri Function(String filePath, {String? serial, String? size})
  _thumbnailUrl;

  TripsOverview? _overview;
  bool _isLoading = false;
  bool _isSaving = false;
  bool _showHidden = false;
  Object? _error;
  int _generation = 0;

  /// The last answer, or null before the first.
  TripsOverview? get overview => _overview;

  /// Whether the trips are loading.
  bool get isLoading => _isLoading;

  /// Whether a home is being saved.
  bool get isSaving => _isSaving;

  /// Why the last load or save failed, or null. The page words it.
  Object? get error => _error;

  /// Whether hidden trips are listed.
  bool get showHidden => _showHidden;

  /// How many trips are hidden.
  int get hiddenCount =>
      _overview?.trips.where((trip) => trip.hidden).length ?? 0;

  /// The trips to list, in the package's terms.
  List<TripItem> get items => [
    for (final trip in _overview?.trips ?? const <Trip>[])
      if (_showHidden || !trip.hidden)
        TripItem(
          id: trip.id,
          title: TripText.title(trip),
          subtitle: TripText.subtitle(trip),
          hidden: trip.hidden,
        ),
  ];

  /// The cover thumbnail of the trip [id], or null for an id not listed.
  Uri? coverUrl(String id) {
    final cover = coverSource(id);
    return cover == null
        ? null
        : _thumbnailUrl(cover.path, serial: cover.serial);
  }

  /// The path and drive of the cover of the trip [id], or null.
  ({String path, String serial})? coverSource(String id) {
    for (final trip in _overview?.trips ?? const <Trip>[]) {
      if (trip.id == id) {
        return (path: trip.coverRelPath, serial: trip.coverSerial);
      }
    }
    return null;
  }

  /// Reloads the trips. The last ones stay listed until the new arrive.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    notifyListeners();
    try {
      final overview = await _getTrips();
      if (generation != _generation) return;
      _overview = overview;
      _error = null;
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    } finally {
      if (generation == _generation) {
        _isLoading = false;
        notifyListeners();
      }
    }
  }

  /// Lists hidden trips too, or stops.
  void toggleShowHidden() {
    _showHidden = !_showHidden;
    notifyListeners();
  }

  /// Confirms the suggested home. Does nothing without one.
  Future<void> useSuggestedHome() async {
    final suggested = _overview?.suggestedHome;
    if (suggested != null) await setHome(suggested);
  }

  /// Saves [home] and reloads the trips measured from it.
  Future<void> setHome(TripHome home) async {
    _isSaving = true;
    notifyListeners();
    try {
      await _setHome(home);
      _error = null;
    } catch (e) {
      _error = e;
      return;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
    await load();
  }
}
