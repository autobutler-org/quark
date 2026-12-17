import 'package:flutter/foundation.dart';
import 'package:quark/models/file_version.dart';
import 'package:quark/models/path_grant.dart';
import 'package:quark/services/file_versions_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/previews_service.dart';
import 'package:quark/services/sharing_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark/utils/quark_document_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_slides/quark_slides.dart' show Presentation;
import 'package:quark_widgets/quark_widgets.dart';

typedef ListFileVersionsFn = Future<List<FileVersion>> Function(String path);
typedef FileVersionContentFn =
    Future<Uint8List> Function(String path, String id);
typedef RestoreFileVersionFn =
    Future<FileVersion> Function(String path, String id);
typedef LoadPrincipalsFn = Future<SharePrincipals> Function();
typedef CreateNamedVersionFn =
    Future<FileVersion> Function(String path, String label);
typedef DeleteFileVersionFn = Future<void> Function(String path, String id);
typedef CurrentContentFn = Future<Uint8List> Function(String path);
typedef FileVersionUrlFn = Uri Function(String path, String id);

/// Reads a word-processing document, or one [version] of it, as the block
/// model; [PreviewsService.document] by default.
typedef LoadDocumentPreviewFn =
    Future<QuarkDocument> Function(
      String path, {
      String? serial,
      String? version,
    });

/// Reads a PowerPoint file, or one [version] of it, as a presentation;
/// [PreviewsService.slides] by default.
typedef LoadSlidesPreviewFn =
    Future<Presentation> Function(
      String path, {
      String? serial,
      String? version,
    });

/// Reads an Excel workbook, or one [version] of it, as `.qsheet` JSON;
/// [PreviewsService.sheet] by default.
typedef LoadSheetPreviewFn =
    Future<Uint8List> Function(String path, {String? serial, String? version});

/// State behind the version history sheet for the file at [path]: its saved
/// versions, the load error, and which version is being restored, deleted or
/// fetched. It also names the current content as a version, and fetches a
/// version beside the live file for a comparison.
///
/// Authors are named from the sharing principals, the one account list a
/// member may read; it is fetched once and a failure only costs the names.
/// The signed-in account, [selfUserId], reads "You", the Quark itself
/// "System", and an account the list does not hold "Unknown user".
class FileVersionsController extends ChangeNotifier with SafeNotifier {
  FileVersionsController({
    required this.path,
    this.selfUserId,
    this.listVersions = FileVersionsService.list,
    this.loadContent = FileVersionsService.content,
    this.restoreVersion = FileVersionsService.restore,
    this.loadPrincipals = SharingService.principals,
    this.createNamedVersion = FileVersionsService.createNamed,
    this.deleteVersion = FileVersionsService.delete,
    this.loadCurrent = _downloadCurrent,
    this.versionUrl = FileVersionsService.contentUrl,
    this.loadDocumentPreview = PreviewsService.document,
    this.loadSlidesPreview = PreviewsService.slides,
    this.loadSheetPreview = PreviewsService.sheet,
  });

  /// The live file's bytes: versions exist on the internal drive only, so
  /// there is no serial.
  static Future<Uint8List> _downloadCurrent(String path) =>
      FilesService.downloadOriginalBytes(path);

  /// The longest name the Quark accepts for a named version.
  static const int maxLabelLength = 100;

  /// The id [saveNamed] uses while it runs, since the version has none yet.
  static const String savingId = '';

  /// The busy id used while fetching two saved versions to compare against
  /// each other (#3155).
  static const String comparingId = 'comparing';

  /// The file's files-relative path on the internal drive.
  final String path;

  /// The signed-in account's id, null when unknown.
  final int? selfUserId;

  final ListFileVersionsFn listVersions;
  final FileVersionContentFn loadContent;
  final RestoreFileVersionFn restoreVersion;
  final LoadPrincipalsFn loadPrincipals;
  final CreateNamedVersionFn createNamedVersion;
  final DeleteFileVersionFn deleteVersion;
  final CurrentContentFn loadCurrent;
  final FileVersionUrlFn versionUrl;
  final LoadDocumentPreviewFn loadDocumentPreview;
  final LoadSlidesPreviewFn loadSlidesPreview;
  final LoadSheetPreviewFn loadSheetPreview;

  List<FileVersion> _versions = const [];
  Map<int, String>? _usernames;
  Object? _error;
  String? _busyId;
  int _generation = 0;

  /// What the last load failed with, null after one that worked. The page
  /// turns it into a sentence.
  Object? get error => _error;

  /// The id of the version being restored or fetched, null when idle.
  String? get busyId => _busyId;

  /// The versions as the Quark listed them, newest first, as the panel renders
  /// them.
  List<FileVersionItem> get items => [
    for (final version in _versions)
      FileVersionItem(
        id: version.id,
        createdAt: version.createdAt,
        sizeLabel: StorageDevice.formatBytes(version.size),
        author: _authorName(version.authorId),
        label: version.label,
        isNamed: version.isNamed,
      ),
  ];

  /// The space every listed version takes, formatted: `1.2 MB`.
  String get usageLabel => StorageDevice.formatBytes(
    _versions.fold<int>(0, (sum, version) => sum + version.size),
  );

  /// The version [id], or null when the listing does not hold it.
  FileVersion? versionFor(String id) {
    for (final version in _versions) {
      if (version.id == id) return version;
    }
    return null;
  }

  /// Fetches the versions. A failure keeps the last good listing and sets
  /// [error]; a slower earlier load never overwrites a newer one.
  Future<void> load() async {
    final generation = ++_generation;
    try {
      // Names are decoration: without them the list still loads.
      _usernames ??= await loadPrincipals().then<Map<int, String>?>(
        (principals) => {
          for (final user in principals.users) user.id: user.username,
        },
        onError: (_) => null,
      );
      final versions = await listVersions(path);
      if (isDisposed || generation != _generation) return;
      _versions = versions;
      _error = null;
    } catch (e) {
      if (isDisposed || generation != _generation) return;
      _error = e;
    }
    notifyListeners();
  }

  /// Puts the file back to version [id] and reloads the list, which now
  /// leads with the "Before restore" backup. Returns what went wrong, or null.
  Future<Object?> restore(String id) =>
      _mutate(id, () => restoreVersion(path, id));

  /// Runs [change] with [id] busy, then reloads the list. Does nothing while
  /// another change is in flight.
  Future<Object?> _mutate(String id, Future<Object?> Function() change) async {
    if (_busyId != null) return null;
    _setBusy(id);
    try {
      await change();
      if (!isDisposed) await load();
      return null;
    } catch (e) {
      return e;
    } finally {
      _setBusy(null);
    }
  }

  /// Saves what the file holds now as a named version called [label] and
  /// reloads the list. Returns what went wrong, or null.
  Future<Object?> saveNamed(String label) =>
      _mutate(savingId, () => createNamedVersion(path, label));

  /// Deletes the named version [id] and reloads the list. Returns what went
  /// wrong, or null.
  Future<Object?> delete(String id) =>
      _mutate(id, () => deleteVersion(path, id));

  /// The bytes of version [id] and of [againstId] (or the live file when
  /// [againstId] is null), in that order, for a comparison. Throws what
  /// either fetch threw.
  Future<(Uint8List, Uint8List)> compareContent(
    String id, {
    String? againstId,
  }) => _busy(againstId == null ? id : comparingId, () async {
    final before = await loadContent(path, id);
    final after = againstId == null
        ? await loadCurrent(path)
        : await loadContent(path, againstId);
    return (before, after);
  });

  /// The bytes of version [id], for a preview. Throws what the fetch threw.
  Future<Uint8List> content(String id) =>
      _busy(id, () => loadContent(path, id));

  /// Version [id] of a word-processing document as the Quark reads it, for a
  /// preview (#4738). Throws what the fetch threw.
  Future<QuarkDocument> document(String id) =>
      _busy(id, () => loadDocumentPreview(path, version: id));

  /// Version [id] of a PowerPoint file as the Quark converts it, for a
  /// preview (#4738). Throws what the fetch threw.
  Future<Presentation> slides(String id) =>
      _busy(id, () => loadSlidesPreview(path, version: id));

  /// Version [id] of an Excel workbook as the `.qsheet` the Quark converts
  /// it to, for a preview (#4745). Throws what the fetch threw.
  Future<Uint8List> sheet(String id) =>
      _busy(id, () => loadSheetPreview(path, version: id));

  /// The text of version [id] and of [againstId] (or the live file when
  /// [againstId] is null), in that order, for a comparison of an office
  /// document of [kind]: a word-processing document ([FileKind.docx]), a
  /// PowerPoint file ([FileKind.slideshow]) or an Excel workbook
  /// ([FileKind.xlsx]), read by the Quark (#4738, #4745, #3155). Throws what
  /// either fetch threw.
  Future<(String, String)> compareText(
    String id,
    FileKind kind, {
    String? againstId,
  }) => _busy(againstId == null ? id : comparingId, () async {
    Future<String> read(String? version) async => switch (kind) {
      FileKind.docx => documentText(
        await loadDocumentPreview(path, version: version),
      ),
      FileKind.xlsx => quarkDocumentText(
        FileKind.qsheet,
        await loadSheetPreview(path, version: version),
      )!,
      _ => presentationText(await loadSlidesPreview(path, version: version)),
    };
    return (await read(id), await read(againstId));
  });

  /// Runs [fetch] with version [id] marked busy.
  Future<T> _busy<T>(String id, Future<T> Function() fetch) async {
    _setBusy(id);
    try {
      return await fetch();
    } finally {
      _setBusy(null);
    }
  }

  /// The URL a player streams version [id] from, for a video preview that
  /// must not download the version whole.
  Uri contentUrl(String id) => versionUrl(path, id);

  String _authorName(int authorId) {
    if (authorId == 0) return 'System';
    if (authorId == selfUserId) return 'You';
    return _usernames?[authorId] ?? 'Unknown user';
  }

  void _setBusy(String? id) {
    if (isDisposed) return;
    _busyId = id;
    notifyListeners();
  }
}
