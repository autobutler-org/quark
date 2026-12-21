import 'package:flutter/foundation.dart';
import 'package:quark/services/sharing_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

typedef LoadSiteFn =
    Future<Uri?> Function({
      required String deviceSerial,
      required String relPath,
    });
typedef SetPublishedFn =
    Future<Uri?> Function({
      required String deviceSerial,
      required String relPath,
      required bool published,
    });

/// Whether one folder is published as a website, and turning that on and off
/// (#1754).
///
/// The calls default to [SharingService]; tests pass fakes.
class SiteController extends ChangeNotifier with SafeNotifier {
  /// Manages the folder at [relPath] on [deviceSerial].
  SiteController({
    required this.deviceSerial,
    required this.relPath,
    LoadSiteFn loadSite = SharingService.site,
    SetPublishedFn setPublished = SharingService.setPublished,
  }) : _loadSite = loadSite,
       _setPublished = setPublished;

  /// The device the folder is on.
  final String deviceSerial;

  /// The folder's path on that device.
  final String relPath;

  final LoadSiteFn _loadSite;
  final SetPublishedFn _setPublished;

  /// Whether the Quark said if the folder is published. False while loading,
  /// for someone who may not publish it, and on a Quark too old to.
  bool get hasLoaded => _hasLoaded;
  bool _hasLoaded = false;

  /// Whether a change is in flight.
  bool get isBusy => _isBusy;
  bool _isBusy = false;

  /// The site's address, or null when the folder is not published.
  Uri? get url => _url;
  Uri? _url;

  /// Asks whether the folder is published. A failure leaves [hasLoaded] false,
  /// so publishing is not offered; the sheet's own load says what went wrong.
  Future<void> load() async {
    try {
      _url = await _loadSite(deviceSerial: deviceSerial, relPath: relPath);
      _hasLoaded = true;
      notifyListeners();
    } catch (error) {
      debugPrint('Could not load whether $relPath is published: $error');
    }
  }

  /// Publishes the folder, or takes its site down. Null on success, otherwise
  /// the failure.
  Future<Object?> setPublished(bool published) async {
    if (_isBusy) return null;
    _isBusy = true;
    notifyListeners();
    try {
      _url = await _setPublished(
        deviceSerial: deviceSerial,
        relPath: relPath,
        published: published,
      );
      return null;
    } catch (error) {
      return error;
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }
}
