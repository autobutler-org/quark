import 'package:flutter/foundation.dart';
import 'package:quark/services/previews_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Reads embedded document properties for a file; [PreviewsService.properties]
/// by default.
typedef LoadDocumentPropertiesFn =
    Future<DocumentProperties> Function(String path, {String? serial});

/// Shared document-properties loading state for read-only office viewer
/// controllers (#3275): lazy fetch on first sheet open, stale-response
/// cancellation on reload or dispose, retry on failure, and a hook to overlay
/// viewer-parsed counts on top of the saved metadata.
mixin DocumentPropertiesMixin on ChangeNotifier {
  /// The file's files-relative path.
  String get path;

  /// The device the file is on, null for the internal drive.
  String? get serial;

  /// Fetches the saved properties from `GET /api/v1/previews/properties`.
  LoadDocumentPropertiesFn get readProperties;

  DocumentProperties? _savedProperties;
  bool _isLoadingProperties = false;
  Object? _propertiesError;
  int _propertiesGeneration = 0;

  /// The document's properties, merging viewer-parsed counts once available;
  /// null until properties have loaded.
  DocumentProperties? get properties {
    final saved = _savedProperties;
    return saved == null ? null : mergeProperties(saved);
  }

  /// Whether properties are currently being fetched.
  bool get isLoadingProperties => _isLoadingProperties;

  /// What the last properties load failed with, null once it succeeds.
  Object? get propertiesError => _propertiesError;

  /// Overlays parsed counts from the loaded document onto [saved]. Subclasses
  /// override this once their parsed counts are ready.
  @protected
  DocumentProperties mergeProperties(DocumentProperties saved) => saved;

  /// Starts loading properties if they have not loaded yet and are not already
  /// in flight.
  void ensurePropertiesLoaded() {
    if (_savedProperties != null || _isLoadingProperties) return;
    loadProperties();
  }

  /// Fetches (or retries) the document's properties, discarding stale
  /// responses from earlier calls.
  Future<void> loadProperties() async {
    final generation = ++_propertiesGeneration;
    _isLoadingProperties = true;
    _propertiesError = null;
    notifyListeners();
    try {
      final loaded = await readProperties(path, serial: serial);
      if (generation != _propertiesGeneration) return;
      _savedProperties = loaded;
    } catch (e) {
      if (generation != _propertiesGeneration) return;
      _propertiesError = e;
    }
    _isLoadingProperties = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _propertiesGeneration++;
    super.dispose();
  }
}
