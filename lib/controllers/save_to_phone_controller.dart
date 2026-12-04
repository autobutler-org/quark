import 'package:flutter/foundation.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_sort.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/save_to_phone.dart';
import 'package:quark/services/album_service.dart';
import 'package:quark/services/download_destination.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/services/phone_gallery.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/task_pool.dart';

/// Puts photos and videos from the Quark into the phone's photo library
/// (#4167): one photo, a selection, an album, or a whole phone backup
/// folder, onto Apple Photos or the Android gallery.
///
/// A run asks for permission to add to the library, finds the files, and
/// saves them [maxConcurrent] at a time. Each file streams to a temporary
/// file, never whole into memory, and that file is deleted once the library
/// has it. A photo keeps its capture date: the EXIF stays inside the file,
/// and the asset's creation date is set from it too. A Live Photo's still
/// and video go in as one Live Photo on iOS.
///
/// A photo the phone already has is skipped. With a phone backup ledger
/// (#4162), a file the phone backed up to that path, or whose SHA-256 the
/// ledger holds, is one the phone has, as long as the library still holds
/// the asset. Otherwise a photo in the library taken at the same moment and
/// the same size in bytes is.
///
/// [cancel] stops after the files being saved. A file that fails is listed
/// with its reason; nothing is deleted anywhere.
///
/// Every platform and service call is a constructor parameter, so a test
/// passes fakes.
class SaveToPhoneController extends ChangeNotifier {
  /// Creates a controller that saves what [items] finds.
  SaveToPhoneController({
    required Future<List<SaveToPhoneItem>> Function() items,
    Future<bool> Function() requestAccess = PhoneGallery.requestAddAccess,
    Future<PhoneGalleryIndex> Function() openIndex = PhoneGallery.index,
    Future<PhoneBackupLedger?> Function() openLedger = signedInLedger,
    Future<SaveToPhoneDetails> Function(SaveToPhoneItem item) describe =
        describeOnQuark,
    Future<PhoneGalleryFile> Function(String serial, String path, String name)
        download =
        PhoneGallery.download,
    Future<String> Function(String path) hash = PhoneGallery.sha256Of,
    Future<String> Function(PhoneGallerySave save) save = PhoneGallery.save,
    int concurrency = maxConcurrent,
  }) : _items = items,
       _requestAccess = requestAccess,
       _openIndex = openIndex,
       _openLedger = openLedger,
       _describe = describe,
       _download = download,
       _hash = hash,
       _save = save,
       _concurrency = concurrency;

  /// Whether this app has a phone photo library to save to: iOS and
  /// Android. The web downloads through the browser instead.
  static bool get isAvailable => PhoneBackupController.runsOnPhone();

  /// How many files download at once.
  static const int maxConcurrent = 2;

  final Future<List<SaveToPhoneItem>> Function() _items;
  final Future<bool> Function() _requestAccess;
  final Future<PhoneGalleryIndex> Function() _openIndex;
  final Future<PhoneBackupLedger?> Function() _openLedger;
  final Future<SaveToPhoneDetails> Function(SaveToPhoneItem item) _describe;
  final Future<PhoneGalleryFile> Function(
    String serial,
    String path,
    String name,
  )
  _download;
  final Future<String> Function(String path) _hash;
  final Future<String> Function(PhoneGallerySave save) _save;
  final int _concurrency;

  SaveToPhonePhase _phase = SaveToPhonePhase.idle;
  int _total = 0;
  int _saved = 0;
  int _skipped = 0;
  final List<SaveToPhoneFailure> _failures = [];
  String? _error;
  bool _canceled = false;
  bool _disposed = false;
  TaskPool<SaveToPhoneItem>? _pool;

  /// Where the run stands.
  SaveToPhonePhase get phase => _phase;

  /// How many files the run has to try.
  int get total => _total;

  /// How many files are in the library now because of this run.
  int get saved => _saved;

  /// How many files were left alone because the phone already has them.
  int get skipped => _skipped;

  /// The files that could not be saved, with why.
  List<SaveToPhoneFailure> get failures => List.unmodifiable(_failures);

  /// How many files have been tried, saved, skipped or failed.
  int get done => _saved + _skipped + _failures.length;

  /// How far along, from 0 to 1.
  double get progress => _total == 0 ? 0 : done / _total;

  /// Why nothing could be saved, while [phase] is
  /// [SaveToPhonePhase.needsAccess] or [SaveToPhonePhase.failed].
  String? get error => _error;

  /// Whether [cancel] was called and the run is finishing the files it had
  /// started.
  bool get isCanceling => _canceled && isRunning;

  /// Whether the run is still going.
  bool get isRunning =>
      _phase == SaveToPhonePhase.preparing ||
      _phase == SaveToPhonePhase.running;

  /// Runs once: asks for access, finds the files and saves them. A second
  /// call does nothing.
  Future<void> start() async {
    if (_phase != SaveToPhonePhase.idle) return;
    _set(SaveToPhonePhase.preparing);
    if (!await _requestAccess()) {
      _error = Errors.photoLibraryAddDenied;
      return _set(SaveToPhonePhase.needsAccess);
    }
    final List<SaveToPhoneItem> items;
    final PhoneGalleryIndex index;
    final _Ledger ledger;
    try {
      items = await _items();
      index = await _openIndex();
      ledger = _Ledger(await _openLedger(), index);
    } catch (e) {
      _error = Errors.message(e, 'find the photos to save');
      return _set(SaveToPhonePhase.failed);
    }
    if (_canceled) return _set(SaveToPhonePhase.canceled);
    final (:files, :videos) = pairLivePhotos(items);
    _total = files.length;
    _set(SaveToPhonePhase.running);
    final pool = _pool = TaskPool<SaveToPhoneItem>(
      concurrency: _concurrency,
      worker: (item) => _saveOne(item, videos[item.key], index, ledger),
    );
    files.forEach(pool.add);
    await pool.drain();
    _set(_canceled ? SaveToPhonePhase.canceled : SaveToPhonePhase.finished);
  }

  /// Stops the run once the files being saved are done. What is saved stays
  /// saved.
  void cancel() {
    if (!isRunning) return;
    _canceled = true;
    _pool?.clear();
    _notify();
  }

  Future<void> _saveOne(
    SaveToPhoneItem item,
    String? pairedVideo,
    PhoneGalleryIndex index,
    _Ledger ledger,
  ) async {
    final downloads = <PhoneGalleryFile>[];
    try {
      if (downloadDestinationFor(item.name) == DownloadDestination.files) {
        return _fail(item, Errors.photoLibraryRefusesKind);
      }
      if (ledger.phoneHasPath(item.path)) return _skip();
      final details = await _describe(item);
      final takenAt = details.takenAt ?? item.takenAt;
      final size = details.size ?? item.size;
      if (takenAt != null &&
          size != null &&
          await index.holds(takenAt: takenAt, size: size)) {
        return _skip();
      }
      final file = await _download(item.serial, item.path, item.name);
      downloads.add(file);
      if (ledger.hasHashes && ledger.phoneHasHash(await _hash(file.path))) {
        return _skip();
      }
      final videoPath = details.liveVideoPath ?? pairedVideo;
      final videoName = videoPath?.split('/').last;
      final video = videoPath == null
          ? null
          : await _download(item.serial, videoPath, videoName!);
      if (video != null) downloads.add(video);
      await _save(
        PhoneGallerySave(
          file: file,
          name: item.name,
          takenAt: takenAt,
          liveVideo: video,
          liveVideoName: videoName,
        ),
      );
      _saved++;
      _notify();
    } catch (e) {
      _fail(item, Errors.saveToPhone(e));
    } finally {
      for (final download in downloads) {
        await download.delete();
      }
    }
  }

  void _skip() {
    _skipped++;
    _notify();
  }

  void _fail(SaveToPhoneItem item, String reason) {
    _failures.add(SaveToPhoneFailure(name: item.name, reason: reason));
    _notify();
  }

  void _set(SaveToPhonePhase phase) {
    _phase = phase;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _canceled = true;
    _pool?.clear();
    super.dispose();
  }

  /// Splits [items] into the files to save, each once, and the Live Photo
  /// videos that go with a still among them.
  ///
  /// A `.mov` or `.mp4` beside a HEIC or JPEG of the same name, ignoring
  /// case, is that still's Live Photo video, the way the Quark pairs them:
  /// it is saved with the still rather than on its own. [videos] maps the
  /// still's [SaveToPhoneItem.key] to the video's path.
  static ({List<SaveToPhoneItem> files, Map<(String, String), String> videos})
  pairLivePhotos(List<SaveToPhoneItem> items) {
    final unique = <(String, String), SaveToPhoneItem>{};
    for (final item in items) {
      unique.putIfAbsent(item.key, () => item);
    }
    String stemKey(SaveToPhoneItem item) {
      final dot = item.path.lastIndexOf('.');
      final stem = dot > item.path.lastIndexOf('/')
          ? item.path.substring(0, dot)
          : item.path;
      return '${item.serial}\n${stem.toLowerCase()}';
    }

    String extension(SaveToPhoneItem item) {
      final dot = item.name.lastIndexOf('.');
      return dot < 0 ? '' : item.name.substring(dot).toLowerCase();
    }

    final stills = <String, SaveToPhoneItem>{
      for (final item in unique.values)
        if (_liveStillExtensions.contains(extension(item))) stemKey(item): item,
    };
    final videos = <(String, String), String>{};
    final paired = <(String, String)>{};
    // A .mov comes before a .mp4, as on the Quark.
    for (final ext in _liveVideoExtensions) {
      for (final item in unique.values) {
        if (extension(item) != ext) continue;
        final still = stills[stemKey(item)];
        if (still == null || videos.containsKey(still.key)) continue;
        videos[still.key] = item.path;
        paired.add(item.key);
      }
    }
    return (
      files: [
        for (final item in unique.values)
          if (!paired.contains(item.key)) item,
      ],
      videos: videos,
    );
  }

  static const _liveStillExtensions = {'.heic', '.heif', '.jpg', '.jpeg'};
  static const _liveVideoExtensions = ['.mov', '.mp4'];

  /// The phone backup ledger of the Quark and account signed in, or null
  /// when signed out.
  static Future<PhoneBackupLedger?> signedInLedger() async {
    final account = PhoneBackupController.signedInAccount();
    return account == null ? null : openPhoneBackupLedger(account.key);
  }

  /// What the Quark says about a photo: its size, its EXIF capture date and
  /// a Live Photo's video. A video, or a photo whose metadata cannot be read,
  /// keeps what its listing said, which only means fewer skips.
  ///
  /// api: GET /api/v0/photos/metadata
  static Future<SaveToPhoneDetails> describeOnQuark(
    SaveToPhoneItem item,
  ) async {
    final fallback = SaveToPhoneDetails(size: item.size, takenAt: item.takenAt);
    if (downloadDestinationFor(item.name) !=
        DownloadDestination.photoLibraryImage) {
      return fallback;
    }
    try {
      final metadata = await FilesService.getPhotoMetadata(
        item.path,
        serial: item.serial.isEmpty ? null : item.serial,
      );
      return SaveToPhoneDetails(
        size: metadata.fileSize,
        takenAt: metadata.exif?.dateTaken ?? item.takenAt,
        liveVideoPath: metadata.livePhotoVideoPath,
      );
    } catch (_) {
      return fallback;
    }
  }

  /// Every photo and video in the folder [path] on [serial] and every folder
  /// under it: what Restore to this phone saves from a phone backup folder.
  /// A file the photo library does not take is left out.
  ///
  /// api: GET /api/v0/files
  static Future<List<SaveToPhoneItem>> folderItems(
    String serial,
    String path, {
    Future<List<FileNode>> Function(String path, {List<String>? serials})
        listFiles =
        _listFiles,
  }) async {
    final items = <SaveToPhoneItem>[];
    final folders = [path];
    while (folders.isNotEmpty) {
      final folder = folders.removeLast();
      for (final node in await listFiles(folder, serials: [serial])) {
        if (node.isDir) {
          folders.add(node.apiPath);
        } else if (downloadDestinationFor(node.name) !=
            DownloadDestination.files) {
          items.add(
            SaveToPhoneItem(
              serial: serial,
              path: node.apiPath,
              size: node.size,
            ),
          );
        }
      }
    }
    return items;
  }

  static Future<List<FileNode>> _listFiles(
    String path, {
    List<String>? serials,
  }) => FilesService.getFiles(path, serials: serials);

  /// Every photo and video in the album [albumId]: what Restore to this
  /// phone saves from an album.
  ///
  /// api: GET /api/v0/albums/{id}/items
  static Future<List<SaveToPhoneItem>> albumItems(
    int albumId, {
    Future<List<PhotoAlbumItem>> Function(int albumId) listItems =
        _listAlbumItems,
  }) async => [
    for (final item in await listItems(albumId))
      SaveToPhoneItem(
        serial: item.deviceSerial,
        path: item.relPath,
        takenAt: item.takenAt,
      ),
  ];

  /// The Quark sends a capture date only under the date-taken sort.
  static Future<List<PhotoAlbumItem>> _listAlbumItems(int albumId) =>
      AlbumService.fetchAlbumItems(albumId, sort: PhotoSortField.taken);
}

/// The phone backup ledger as Save to phone reads it: by the path a file
/// was backed up to, and by its SHA-256. An entry counts only while the
/// library still holds its asset, or while the library cannot be read to
/// say otherwise.
class _Ledger {
  _Ledger(PhoneBackupLedger? ledger, this._index) {
    for (final entry in ledger?.all ?? const <PhoneBackupLedgerEntry>[]) {
      if (entry.path.isNotEmpty) _byPath[_trim(entry.path)] = entry;
      (_bySha[entry.sha256] ??= []).add(entry);
    }
  }

  final PhoneGalleryIndex _index;
  final Map<String, PhoneBackupLedgerEntry> _byPath = {};
  final Map<String, List<PhoneBackupLedgerEntry>> _bySha = {};

  static String _trim(String path) => path.replaceFirst(RegExp(r'^/+'), '');

  bool _stillOnPhone(PhoneBackupLedgerEntry entry) =>
      !_index.canRead || _index.hasAsset(entry.assetId);

  /// Whether the ledger has any hashes to compare.
  bool get hasHashes => _bySha.isNotEmpty;

  /// Whether this phone backed up the file at [path] and still has it.
  bool phoneHasPath(String path) {
    final entry = _byPath[_trim(path)];
    return entry != null && _stillOnPhone(entry);
  }

  /// Whether this phone backed up a file hashing to [sha256] and still has
  /// it.
  bool phoneHasHash(String sha256) =>
      _bySha[sha256]?.any(_stillOnPhone) ?? false;
}
