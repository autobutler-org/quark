import 'package:flutter/foundation.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_export.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/controllers/file_browser_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What a finished export did, for the sheet to report.
enum PhotoExportDone {
  /// One new file was written on the Quark.
  written,

  /// A job is exporting several photos.
  queued,

  /// The export was saved to this device.
  downloaded,
}

/// The state behind the photo export sheet (#4209): the choices made, the
/// folder picked, and the export under way or failed.
///
/// A folder is picked on the drive of the first photo. Download is offered
/// for one photo only; several are written on the Quark by one job.
class PhotoExportController extends ChangeNotifier {
  /// Creates a controller for [photos]. The service calls default to the
  /// real ones; a test passes its own.
  PhotoExportController({
    required this.photos,
    Future<PhotoExportOutcome> Function(
      List<({String serial, String relPath})> photos,
      PhotoExportSettings settings, {
      String? folder,
      String folderSerial,
    })?
    exportPhotos,
    Future<String?> Function(
      String relPath,
      PhotoExportSettings settings, {
      String? serial,
    })?
    savePhotoExport,
    Future<List<FileNode>> Function(String path, String serial)? listFiles,
  }) : assert(photos.isNotEmpty, 'an export needs a photo'),
       _exportPhotos = exportPhotos ?? FilesService.exportPhotos,
       _savePhotoExport = savePhotoExport ?? FilesService.savePhotoExport,
       _listFiles = listFiles ?? _filesOn;

  /// The photos to export, each on its device.
  final List<({String serial, String relPath})> photos;

  final Future<PhotoExportOutcome> Function(
    List<({String serial, String relPath})> photos,
    PhotoExportSettings settings, {
    String? folder,
    String folderSerial,
  })
  _exportPhotos;
  final Future<String?> Function(
    String relPath,
    PhotoExportSettings settings, {
    String? serial,
  })
  _savePhotoExport;
  final Future<List<FileNode>> Function(String path, String serial) _listFiles;

  /// The formats the Quark cannot save, each with why. Go ships JPEG and
  /// PNG encoders; WebP, AVIF and HEIC need an encoder the Quark does not
  /// have (#4201, #2382).
  static const Map<PhotoExportFormat, String> unavailableFormats = {
    PhotoExportFormat.webp: "The Quark can't save photos in these formats yet.",
    PhotoExportFormat.avif: "The Quark can't save photos in these formats yet.",
    PhotoExportFormat.heic: "The Quark can't save photos in these formats yet.",
  };

  PhotoExportSettings _settings = const PhotoExportSettings();
  String? _folder;
  bool _exporting = false;
  String? _error;
  bool _disposed = false;

  /// The choices made so far.
  PhotoExportSettings get settings => _settings;

  /// The drive the folder picker browses: the first photo's.
  String get serial => photos.first.serial;

  /// The folder picked, `/` for the top of the drive, or null.
  String? get folder => _folder;

  /// The folder picked, as the form names it, or null.
  String? get folderName {
    final folder = _folder;
    if (folder == null) return null;
    final name = folder.split('/').where((part) => part.isNotEmpty).lastOrNull;
    return name ?? 'Top folder';
  }

  /// Whether Download is offered: for one photo only.
  bool get allowDownload => photos.length == 1;

  /// Whether an export is under way.
  bool get isExporting => _exporting;

  /// Why the last export failed, or null.
  String? get error => _error;

  /// Takes the form's latest choices.
  void update(PhotoExportSettings settings) {
    if (_disposed) return;
    _settings = settings;
    notifyListeners();
  }

  /// Exports into [folder] on [serial] from now on.
  void selectFolder(String folder) {
    if (_disposed) return;
    _folder = folder;
    _settings = _settings.copyWith(destination: PhotoExportDestination.folder);
    notifyListeners();
  }

  /// Lists [path] on the drive the folder picker browses.
  Future<List<FileNode>> listFolder(String path) => _listFiles(path, serial);

  /// Runs the export. Answers what it did, or null when it failed, which
  /// sets [error], or when the person canceled a save dialog.
  Future<PhotoExportDone?> export() async {
    if (_disposed || _exporting) return null;
    _exporting = true;
    _error = null;
    notifyListeners();
    try {
      if (_settings.destination == PhotoExportDestination.download) {
        final photo = photos.single;
        final saved = await _savePhotoExport(
          photo.relPath,
          _settings,
          serial: photo.serial,
        );
        return saved == null ? null : PhotoExportDone.downloaded;
      }
      final inFolder = _settings.destination == PhotoExportDestination.folder;
      final outcome = await _exportPhotos(
        photos,
        _settings,
        folder: inFolder ? _folder : null,
        folderSerial: serial,
      );
      return outcome.jobId != null
          ? PhotoExportDone.queued
          : PhotoExportDone.written;
    } catch (e) {
      _error = Errors.photoExport(e, count: photos.length);
      return null;
    } finally {
      _exporting = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  static Future<List<FileNode>> _filesOn(String path, String serial) =>
      const FileBrowserController().fetchDeviceFiles(path, serial);
}
