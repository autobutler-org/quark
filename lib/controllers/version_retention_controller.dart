import 'package:flutter/foundation.dart';
import 'package:quark/models/version_retention.dart';
import 'package:quark/services/file_versions_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef LoadRetentionFn = Future<VersionRetention> Function(String path);
typedef PreviewRetentionFn =
    Future<VersionUsage> Function(String path, VersionPolicy policy);
typedef SetRetentionFn =
    Future<void> Function(String path, VersionPolicy policy);

/// State behind a folder's version history settings (#4713): what the
/// folder keeps, the choice being edited, what that choice would remove, and
/// the save.
///
/// Every change to the choice asks the Quark what it would remove, so the
/// sheet can say so before anything is saved; a slower answer for an older
/// choice never overwrites a newer one. Saving removes nothing itself: the
/// Quark queues a job that does.
class VersionRetentionController extends ChangeNotifier with SafeNotifier {
  VersionRetentionController({
    required this.path,
    this.loadRetention = FileVersionsService.retention,
    this.previewRetention = FileVersionsService.previewRetention,
    this.setRetention = FileVersionsService.setRetention,
  });

  /// The folder's files-relative path on the internal drive; empty for the
  /// root.
  final String path;

  final LoadRetentionFn loadRetention;
  final PreviewRetentionFn previewRetention;
  final SetRetentionFn setRetention;

  VersionRetention? _retention;
  VersionPolicy _draft = VersionPolicy.fallback;
  VersionUsage? _removes;
  bool _isPreviewing = false;
  bool _isSaving = false;
  Object? _error;
  int _previewGeneration = 0;

  /// What the folder keeps and uses, null until the first load lands.
  VersionRetention? get retention => _retention;

  /// The choice being edited.
  VersionPolicy get draft => _draft;

  /// What saving [draft] removes; null while it is unknown.
  VersionUsage? get removes => _removes;

  /// Whether [removes] is being worked out.
  bool get isPreviewing => _isPreviewing;

  /// Whether a save is in flight.
  bool get isSaving => _isSaving;

  /// What the last load or preview failed with, null after one that worked.
  Object? get error => _error;

  /// Whether [draft] differs from what the folder keeps now.
  bool get isChanged {
    final retention = _retention;
    return retention != null && _draft != retention.policy;
  }

  /// [VersionRetention.usage] as the panel shows it.
  VersionRetentionUsage? get usageItem {
    final usage = _retention?.usage;
    return usage == null ? null : _item(usage);
  }

  /// [removes] as the panel shows it.
  VersionRetentionUsage? get removesItem {
    final removes = _removes;
    return removes == null ? null : _item(removes);
  }

  static VersionRetentionUsage _item(VersionUsage usage) =>
      VersionRetentionUsage(
        files: usage.files,
        versions: usage.versions,
        sizeLabel: StorageDevice.formatBytes(usage.bytes),
        deletedFiles: usage.deletedFiles,
      );

  /// Fetches what the folder keeps and uses, and resets the choice to it.
  Future<void> load() async {
    try {
      final retention = await loadRetention(path);
      if (isDisposed) return;
      _retention = retention;
      _draft = retention.policy;
      _removes = null;
      _error = null;
    } catch (e) {
      if (isDisposed) return;
      _error = e;
    }
    notifyListeners();
  }

  /// Chooses to keep [maxVersions] automatic versions of each file.
  Future<void> setMaxVersions(int maxVersions) =>
      _choose(_draft.copyWith(maxVersions: maxVersions));

  /// Chooses to keep each automatic version [maxAgeDays] days.
  Future<void> setMaxAgeDays(int maxAgeDays) =>
      _choose(_draft.copyWith(maxAgeDays: maxAgeDays));

  Future<void> _choose(VersionPolicy draft) async {
    _draft = draft;
    _removes = null;
    final generation = ++_previewGeneration;
    _isPreviewing = isChanged;
    notifyListeners();
    if (!isChanged) return;
    try {
      final removes = await previewRetention(path, draft);
      if (isDisposed || generation != _previewGeneration) return;
      _removes = removes;
      _error = null;
    } catch (e) {
      if (isDisposed || generation != _previewGeneration) return;
      _error = e;
    }
    _isPreviewing = false;
    notifyListeners();
  }

  /// Saves [draft] and reloads. Returns what went wrong, or null.
  Future<Object?> save() async {
    if (_isSaving || !isChanged) return null;
    _isSaving = true;
    notifyListeners();
    try {
      await setRetention(path, _draft);
      if (!isDisposed) await load();
      return null;
    } catch (e) {
      return e;
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }
}
