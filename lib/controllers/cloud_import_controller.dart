import 'dart:async';
import 'dart:math' as math;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/file_node.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/takeout_import.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/dropped_file_reader.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/jobs_service.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/takeout_import_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/folder_picker.dart';
import 'package:quark/utils/quark_widget_items.dart';
import 'package:quark/utils/upload_config.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Function signature for creating the destination folder on the Quark.
typedef CloudImportCreateFolderFn =
    Future<void> Function(
      String folderPath,
      String folderName, {
      String? serial,
    });

/// Function signature for uploading a whole `.zip` file via multipart POST.
typedef CloudImportUploadWholeFn =
    Future<List<String>> Function(
      String uploadPath,
      List<http.MultipartFile> formDataFiles, {
      String? serial,
      bool overwrite,
      bool keepBoth,
    });

/// Function signature for listing top-level entries inside an uploaded archive.
typedef CloudImportListArchiveFn =
    Future<List<FileNode>> Function(
      String filePath, {
      String subPath,
      String? serial,
    });

/// Function signature for extracting one uploaded archive on the Quark.
typedef CloudImportExtractFileFn =
    Future<void> Function(String filePath, {String? serial});

/// Function signature for starting a Google Takeout import job on the Quark.
typedef CloudImportStartTakeoutFn =
    Future<QueuedTakeoutImport> Function(String archivePath, {String? serial});

/// Function signature for listing jobs of the given [kinds].
typedef CloudImportListJobsFn =
    Future<List<Job>> Function({required List<String> kinds});

/// Function signature for picking `.zip` files from the user's device.
typedef CloudImportPickFilesFn = Future<List<PendingUpload>> Function();

Future<List<PendingUpload>> _defaultPickZipFiles() =>
    pickFileUploads(extensions: const ['zip']);

Stream<FileEvent> _appEvents() {
  EventsService.instance.start();
  return EventsService.instance.events;
}

/// Formats [date] as `YYYY-MM-DD` for default dated import folder names.
String formatCloudImportDate(DateTime date) {
  final y = date.year.toString().padLeft(4, '0');
  final m = date.month.toString().padLeft(2, '0');
  final d = date.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

/// Default dated target folder name for [provider] on [date], e.g.
/// `Google Takeout 2026-12-17`.
String defaultCloudImportFolderName(
  CloudImportProvider provider,
  DateTime date,
) => '${provider.defaultFolderPrefix} ${formatCloudImportDate(date)}';

const Set<String> _mediaExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.heic',
  '.heif',
  '.webp',
  '.gif',
  '.mp4',
  '.mov',
  '.m4v',
};

/// Whether [entries] returned by `FilesService.listArchiveEntries` indicate a
/// Google Takeout export structure (`Takeout/` root, `.supplemental-metadata.json`,
/// or `.json` sidecars beside photos/videos).
bool looksLikeTakeoutArchive(List<FileNode> entries) {
  final mediaNames = <String>{};
  final jsonNames = <String>[];

  for (final entry in entries) {
    final trimmedName = trimTrailingSlashes(entry.name).toLowerCase();
    final trimmedPath = toRootDir(entry.apiPath).toLowerCase();

    if (trimmedName == 'takeout' ||
        trimmedPath == 'takeout' ||
        trimmedPath.startsWith('takeout/')) {
      return true;
    }
    if (trimmedName.endsWith('.supplemental-metadata.json')) {
      return true;
    }
    if (!entry.isDir) {
      if (trimmedName.endsWith('.json')) {
        jsonNames.add(trimmedName);
      } else if (_mediaExtensions.any(trimmedName.endsWith)) {
        mediaNames.add(trimmedName);
      }
    }
  }

  for (final jsonName in jsonNames) {
    for (final mediaName in mediaNames) {
      if (jsonName.startsWith('$mediaName.')) {
        return true;
      }
    }
  }
  return false;
}

class _QueuedArchive {
  _QueuedArchive({required this.item, required this.upload});

  final CloudImportFile item;
  final PendingUpload upload;
}

class _ImportCanceled implements Exception {
  const _ImportCanceled();
}

/// State and orchestration behind the guided cloud provider import wizard
/// (`CloudImportPage`, #904).
///
/// Manages wizard step navigation, destination drive loading, `.zip` file
/// queueing, chunked or whole-file uploading with progress, Google Takeout
/// structure detection and job monitoring, and sequential archive extraction
/// for non-Takeout providers.
///
/// Every service dependency is injectable so tests can run deterministically
/// without a server or mocking library.
class CloudImportController extends ChangeNotifier {
  /// Creates a controller with real service defaults that tests may override.
  CloudImportController({
    Future<List<StorageDevice>> Function() listDevices = listDevicesFresh,
    CloudImportPickFilesFn pickZipFiles = _defaultPickZipFiles,
    CloudImportCreateFolderFn createFolder = FilesService.createFolder,
    CloudImportUploadWholeFn uploadWhole = FilesService.uploadFilesFromFormData,
    ResumableUploadClient? resumableClient,
    CloudImportListArchiveFn listArchiveEntries =
        FilesService.listArchiveEntries,
    CloudImportExtractFileFn extractFile = FilesService.extractFile,
    CloudImportStartTakeoutFn startTakeoutImport = TakeoutImportService.start,
    CloudImportListJobsFn listJobs = JobsService.listJobs,
    Stream<FileEvent> Function() events = _appEvents,
    DateTime Function() now = DateTime.now,
    int chunkSizeBytes = UploadConfig.chunkSizeBytes,
    int chunkedThresholdBytes = UploadConfig.chunkedUploadThresholdBytes,
    Duration pollInterval = const Duration(seconds: 2),
    bool Function()? isAdmin,
    String? Function()? currentUsername,
  }) : _listDevices = listDevices,
       _pickZipFiles = pickZipFiles,
       _createFolder = createFolder,
       _uploadWhole = uploadWhole,
       _resumableClient = resumableClient ?? ResumableUploadService.instance,
       _listArchiveEntries = listArchiveEntries,
       _extractFile = extractFile,
       _startTakeoutImport = startTakeoutImport,
       _listJobs = listJobs,
       _events = events,
       _now = now,
       _chunkSizeBytes = chunkSizeBytes,
       _chunkedThresholdBytes = chunkedThresholdBytes,
       _pollInterval = pollInterval,
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _currentUsername =
           currentUsername ?? (() => AppSettings.instance.username) {
    _targetFolderName = defaultCloudImportFolderName(
      CloudImportProvider.byId(CloudImportProviderId.googleTakeout),
      _now(),
    );
  }

  final Future<List<StorageDevice>> Function() _listDevices;
  final CloudImportPickFilesFn _pickZipFiles;
  final CloudImportCreateFolderFn _createFolder;
  final CloudImportUploadWholeFn _uploadWhole;
  final ResumableUploadClient _resumableClient;
  final CloudImportListArchiveFn _listArchiveEntries;
  final CloudImportExtractFileFn _extractFile;
  final CloudImportStartTakeoutFn _startTakeoutImport;
  final CloudImportListJobsFn _listJobs;
  final Stream<FileEvent> Function() _events;
  final DateTime Function() _now;
  final int _chunkSizeBytes;
  final int _chunkedThresholdBytes;
  final Duration _pollInterval;

  /// The signed-in account, which decides where an import may go (#5140).
  final bool Function() _isAdmin;
  final String? Function() _currentUsername;

  CloudImportStep _step = CloudImportStep.chooseProvider;
  CloudImportProviderId? _selectedProviderId;
  List<UploadTarget> _drives = const [];
  bool _drivesLoaded = false;
  bool _drivesLoading = false;
  String? _drivesError;
  String? _selectedDriveSerial;
  String _targetFolderName = '';
  bool _folderEditedByUser = false;
  String? _validationError;
  String? _fileWarning;
  final List<_QueuedArchive> _queue = [];
  int _nextFileId = 0;

  CloudImportProgress _progress = const CloudImportProgress();
  final Map<String, String> _uploadedPathsById = {};
  final Set<String> _extractedPaths = {};
  bool _cancelled = false;
  bool _disposed = false;
  StreamSubscription<FileEvent>? _eventSub;
  Timer? _pollTimer;

  /// Active wizard step.
  CloudImportStep get step => _step;

  /// Selected cloud provider, or null before the user picks one.
  CloudImportProviderId? get selectedProviderId => _selectedProviderId;

  /// Selected provider definition, or null before selection.
  CloudImportProvider? get selectedProvider => _selectedProviderId == null
      ? null
      : CloudImportProvider.byId(_selectedProviderId!);

  /// Available storage drives.
  List<UploadTarget> get drives => _drives;

  /// Whether storage drives are loading.
  bool get drivesLoading => _drivesLoading;

  /// Error text from the last failed drive load, or null.
  String? get drivesError => _drivesError;

  /// Selected destination drive serial (`''` for internal), or null.
  String? get selectedDriveSerial => _selectedDriveSerial;

  /// Destination folder name: at the top of the drive for an admin, and in
  /// the account's home for anyone else (#5140).
  String get targetFolderName => _targetFolderName;

  /// Inline validation error for [targetFolderName], or null.
  String? get validationError => _validationError;

  /// Non-blocking warning about skipped non-zip files, or null.
  String? get fileWarning => _fileWarning;

  /// Queued `.zip` archives for display in the wizard.
  List<CloudImportFile> get files =>
      List.unmodifiable([for (final entry in _queue) entry.item]);

  /// Current progress, completion, or failure snapshot.
  CloudImportProgress get progress => _progress;

  /// Selects [id] on step 1 and updates the default dated folder name unless
  /// the user already customized it.
  void selectProvider(CloudImportProviderId id) {
    _selectedProviderId = id;
    if (!_folderEditedByUser) {
      _targetFolderName = defaultCloudImportFolderName(
        CloudImportProvider.byId(id),
        _now(),
      );
      _validationError = null;
    }
    _notify();
  }

  /// Advances one step forward (1 -> 2 -> 3), loading drives when entering
  /// step 3 for the first time.
  void nextStep() {
    switch (_step) {
      case CloudImportStep.chooseProvider:
        if (_selectedProviderId == null) return;
        _step = CloudImportStep.instructions;
      case CloudImportStep.instructions:
        _step = CloudImportStep.upload;
        if (!_drivesLoaded && !_drivesLoading) {
          unawaited(loadDrives());
        }
      case CloudImportStep.upload:
      case CloudImportStep.progress:
        return;
    }
    _notify();
  }

  /// Moves one step back (3 -> 2 -> 1), or returns from a failed step 4 back
  /// to step 3.
  void previousStep() {
    switch (_step) {
      case CloudImportStep.chooseProvider:
        return;
      case CloudImportStep.instructions:
        _step = CloudImportStep.chooseProvider;
      case CloudImportStep.upload:
        _step = CloudImportStep.instructions;
      case CloudImportStep.progress:
        if (_progress.isRunning) return;
        _step = CloudImportStep.upload;
    }
    _notify();
  }

  /// Loads storage drives and defaults to the internal drive when available.
  Future<void> loadDrives() async {
    _drivesLoading = true;
    _drivesError = null;
    _notify();
    try {
      // A home is on built-in storage alone, and only an admin may write
      // anywhere else (#5140).
      final isAdmin = _isAdmin();
      final drives = [
        for (final device in await _listDevices())
          if (isAdmin || device.serial.isEmpty) device.toUploadTarget(),
      ];
      if (_disposed) return;
      _drives = drives;
      _drivesLoaded = true;
      final usable = [
        for (final drive in drives)
          if (drive.unavailableReason == null) drive,
      ];
      final currentStillUsable = usable.any(
        (d) => d.serial == _selectedDriveSerial,
      );
      if (!currentStillUsable) {
        final preferred =
            usable.where((d) => d.isInternal).firstOrNull ??
            usable.where((d) => d.isDefault).firstOrNull ??
            usable.firstOrNull;
        _selectedDriveSerial = preferred?.serial ?? '';
      }
    } catch (e) {
      if (_disposed) return;
      _drivesError = Errors.message(e, 'load your storage drives');
    }
    _drivesLoading = false;
    _notify();
  }

  /// Chooses destination drive [serial]. Changing drives resets any prior
  /// session upload cache so retry uploads to the newly chosen drive.
  void selectDrive(String serial) {
    if (serial == _selectedDriveSerial) return;
    _selectedDriveSerial = serial;
    _uploadedPathsById.clear();
    _extractedPaths.clear();
    _notify();
  }

  /// Updates the destination folder name and clears validation errors.
  void setTargetFolderName(String value) {
    _targetFolderName = value;
    _folderEditedByUser = true;
    _validationError = null;
    _uploadedPathsById.clear();
    _extractedPaths.clear();
    _notify();
  }

  /// Opens the platform file picker for `.zip` archives and queues valid picks.
  Future<void> pickFiles() async {
    final picked = await _pickZipFiles();
    if (_disposed || picked.isEmpty) return;
    addPendingUploads(picked);
  }

  /// Flattens files dragged and dropped onto the page, resolves sizes where
  /// available, and queues `.zip` archives.
  Future<void> addDroppedItems(List<DropItem> items) async {
    final flattened = flattenDroppedItems(
      items,
      buildUpload: (file, name) async {
        final bytes = await readDroppedFileBytes(file);
        if (bytes == null) return null;
        return http.MultipartFile.fromBytes('files', bytes, filename: name);
      },
      openChunkSource: openDroppedFileChunkSource,
    );
    final sizes = await _resolveDropSizes(items);
    if (_disposed) return;
    final enriched = [
      for (final upload in flattened.uploads)
        PendingUpload(
          relativeDir: upload.relativeDir,
          name: upload.name,
          sizeBytes: upload.sizeBytes ?? sizes[upload.name.toLowerCase()],
          build: upload.build,
          openChunkSource: upload.openChunkSource,
          renderThumbnail: upload.renderThumbnail,
          renderPreview: upload.renderPreview,
        ),
    ];
    addPendingUploads(enriched);
  }

  Future<Map<String, int>> _resolveDropSizes(List<DropItem> items) async {
    final result = <String, int>{};
    Future<void> walk(List<DropItem> level) async {
      for (final item in level) {
        if (item is DropItemDirectory) {
          await walk(item.children);
        } else if (item is DropItemFile) {
          try {
            final len = await item.length();
            if (len >= 0) {
              result[item.name.trim().toLowerCase()] = len;
            }
          } catch (_) {
            // Size is informational; ignore unreadable drop lengths.
          }
        }
      }
    }

    await walk(items);
    return result;
  }

  /// Validates and appends [incoming] uploads to the queue, rejecting non-zip
  /// files with a clear warning and skipping duplicate filenames.
  void addPendingUploads(List<PendingUpload> incoming) {
    final existingNames = {
      for (final entry in _queue) entry.item.name.toLowerCase(),
    };
    var skippedNonZip = 0;

    for (final upload in incoming) {
      final name = upload.name.trim();
      if (name.isEmpty) continue;
      if (!name.toLowerCase().endsWith('.zip')) {
        skippedNonZip++;
        continue;
      }
      if (!existingNames.add(name.toLowerCase())) continue;
      final id = 'file_${++_nextFileId}';
      _queue.add(
        _QueuedArchive(
          item: CloudImportFile(
            id: id,
            name: name,
            sizeBytes: upload.sizeBytes,
          ),
          upload: upload,
        ),
      );
    }

    _fileWarning = skippedNonZip > 0
        ? Errors.notZipArchives(skippedNonZip)
        : null;
    _notify();
  }

  /// Removes the queued archive with [id].
  void removeFile(String id) {
    _queue.removeWhere((entry) => entry.item.id == id);
    final removedPath = _uploadedPathsById.remove(id);
    if (removedPath != null) {
      _extractedPaths.remove(removedPath);
    }
    _notify();
  }

  /// Requests cancellation of an active upload at the next file or chunk
  /// boundary.
  void cancelImport() {
    if (_progress.phase != CloudImportPhase.uploading) return;
    _cancelled = true;
    _notify();
  }

  /// Resets the wizard to step 1 for another import run.
  void resetForMore() {
    _stopJobTracking();
    _step = CloudImportStep.chooseProvider;
    _queue.clear();
    _uploadedPathsById.clear();
    _extractedPaths.clear();
    _fileWarning = null;
    _validationError = null;
    _folderEditedByUser = false;
    final provider =
        selectedProvider ??
        CloudImportProvider.byId(CloudImportProviderId.googleTakeout);
    _targetFolderName = defaultCloudImportFolderName(provider, _now());
    _progress = const CloudImportProgress();
    _cancelled = false;
    _notify();
  }

  /// Validates inputs, uploads queued archives into a folder at the top of
  /// the drive, or in the account's home when it is not an admin (#5140),
  /// detects Google Takeout exports (by selection, filename, or zip entries),
  /// and dispatches either `TakeoutImportService.start` or sequential
  /// `FilesService.extractFile`.
  Future<void> startImport() async {
    if (_progress.isRunning || _queue.isEmpty) return;

    final name = _targetFolderName.trim();
    final folderError = _validateFolderName(name);
    if (folderError != null) {
      _validationError = folderError;
      _notify();
      return;
    }

    final folder = toRootDir(
      joinPath(
        landingPath(isAdmin: _isAdmin(), username: _currentUsername()),
        name,
      ),
    );
    _validationError = null;
    _cancelled = false;
    _step = CloudImportStep.progress;
    final serial = _selectedDriveSerial ?? '';
    final serialParam = serialOrNull(serial);
    final entries = List<_QueuedArchive>.of(_queue);

    final totalBytes = entries.fold<int>(
      0,
      (sum, entry) => sum + (entry.item.sizeBytes ?? 0),
    );
    var uploadedBytesSoFar = 0;
    for (final entry in entries) {
      if (_uploadedPathsById.containsKey(entry.item.id)) {
        uploadedBytesSoFar += entry.item.sizeBytes ?? 0;
      }
    }

    _progress = CloudImportProgress(
      phase: CloudImportPhase.uploading,
      statusLabel: 'Creating folder $name…',
      totalFiles: entries.length,
      bytesUploaded: uploadedBytesSoFar,
      totalBytes: totalBytes,
      fraction: totalBytes > 0 ? uploadedBytesSoFar / totalBytes : null,
      destinationFolder: folder,
    );
    _notify();

    try {
      await _ensureFolder(folder, serialParam);

      // Upload every archive not yet uploaded in this session.
      final uploadedPaths = <String>[];
      for (var i = 0; i < entries.length; i++) {
        if (_disposed) return;
        if (_cancelled) throw const _ImportCanceled();

        final entry = entries[i];
        final alreadyUploaded = _uploadedPathsById[entry.item.id];
        if (alreadyUploaded != null) {
          uploadedPaths.add(alreadyUploaded);
          continue;
        }

        final fileBaseBytes = uploadedBytesSoFar;
        final landedPath = await _uploadOneArchive(
          entry: entry,
          index: i,
          totalFiles: entries.length,
          folder: folder,
          serial: serialParam,
          fileBaseBytes: fileBaseBytes,
          totalBatchBytes: totalBytes,
        );
        if (_disposed) return;
        uploadedBytesSoFar = fileBaseBytes + (entry.item.sizeBytes ?? 0);
        _uploadedPathsById[entry.item.id] = landedPath;
        uploadedPaths.add(landedPath);
      }

      if (_cancelled) throw const _ImportCanceled();

      // Inspect archives to decide between Takeout importer and plain extract.
      _progress = CloudImportProgress(
        phase: CloudImportPhase.inspecting,
        statusLabel: 'Checking archive contents…',
        totalFiles: uploadedPaths.length,
        destinationFolder: folder,
      );
      _notify();

      final isTakeout = await _shouldUseTakeoutImporter(
        uploadedPaths: uploadedPaths,
        serial: serialParam,
      );
      if (_disposed) return;

      if (isTakeout) {
        await _runTakeoutImport(
          uploadedPaths: uploadedPaths,
          folder: folder,
          serial: serialParam,
        );
      } else {
        await _runStandardExtraction(
          uploadedPaths: uploadedPaths,
          folder: folder,
          serial: serialParam,
        );
      }
    } on _ImportCanceled {
      if (_disposed) return;
      _progress = CloudImportProgress(
        phase: CloudImportPhase.failed,
        error: Errors.cloudImportCanceled,
        destinationFolder: folder,
        importedArchiveCount: _extractedPaths.length,
      );
      _notify();
    } catch (e) {
      if (_disposed) return;
      _progress = CloudImportProgress(
        phase: CloudImportPhase.failed,
        error: e is _ControllerError
            ? e.userMessage
            : Errors.message(e, 'import your cloud archives'),
        destinationFolder: folder,
        importedArchiveCount: _extractedPaths.length,
      );
      _notify();
    } finally {
      _stopJobTracking();
    }
  }

  String? _validateFolderName(String trimmed) {
    if (trimmed.isEmpty) return Errors.nameBlank;
    if (trimmed.contains('/') ||
        trimmed.contains(r'\') ||
        trimmed.contains('..')) {
      return Errors.invalidImportFolderName;
    }
    return null;
  }

  Future<void> _ensureFolder(String folder, String? serial) async {
    try {
      await _createFolder(
        parentPath(folder),
        _basename(folder),
        serial: serial,
      );
    } on ApiException catch (e) {
      // A 409 means the dated folder already exists (e.g. retrying or adding a
      // second batch on the same day), which is fine.
      if (e.statusCode != 409) {
        throw _ControllerError(Errors.message(e, 'create the import folder'));
      }
    } catch (e) {
      throw _ControllerError(Errors.message(e, 'create the import folder'));
    }
  }

  Future<String> _uploadOneArchive({
    required _QueuedArchive entry,
    required int index,
    required int totalFiles,
    required String folder,
    required String? serial,
    required int fileBaseBytes,
    required int totalBatchBytes,
  }) async {
    final name = entry.item.name;
    final upload = entry.upload;

    void emitUploadProgress(int fileBytesSent, int fileTotal) {
      final bytesSent = fileBaseBytes + fileBytesSent;
      final denom = totalBatchBytes > 0 ? totalBatchBytes : fileTotal;
      final fraction = denom > 0
          ? (bytesSent / denom).clamp(0.0, 1.0)
          : index / totalFiles;
      _progress = CloudImportProgress(
        phase: CloudImportPhase.uploading,
        statusLabel: 'Uploading file ${index + 1} of $totalFiles…',
        detailLabel: name,
        currentFileIndex: index + 1,
        totalFiles: totalFiles,
        bytesUploaded: bytesSent,
        totalBytes: totalBatchBytes > 0 ? totalBatchBytes : fileTotal,
        fraction: fraction,
        destinationFolder: folder,
      );
      _notify();
    }

    emitUploadProgress(0, entry.item.sizeBytes ?? 0);

    UploadChunkSource? chunkSource;
    final openSource = upload.openChunkSource;
    if (openSource != null) {
      try {
        chunkSource = await openSource();
      } catch (_) {
        chunkSource = null;
      }
    }

    if (chunkSource != null && chunkSource.size >= _chunkedThresholdBytes) {
      try {
        return await _uploadChunkedArchive(
          name: name,
          source: chunkSource,
          folder: folder,
          serial: serial,
          onProgress: (sent) => emitUploadProgress(sent, chunkSource!.size),
        );
      } finally {
        chunkSource.release();
      }
    }
    chunkSource?.release();

    try {
      final part = await upload.build();
      if (part == null) {
        throw _ControllerError(Errors.couldNot('read $name'));
      }
      final paths = await _uploadWhole(
        folder,
        [part],
        serial: serial,
        overwrite: false,
        keepBoth: true,
      );
      final landed = paths.isNotEmpty
          ? toRootDir(paths.first)
          : toRootDir(joinPath(folder, name));
      emitUploadProgress(entry.item.sizeBytes ?? 0, entry.item.sizeBytes ?? 0);
      return landed;
    } on _ControllerError {
      rethrow;
    } catch (e) {
      throw _ControllerError(Errors.message(e, 'upload $name'));
    }
  }

  Future<String> _uploadChunkedArchive({
    required String name,
    required UploadChunkSource source,
    required String folder,
    required String? serial,
    required ValueChanged<int> onProgress,
  }) async {
    final total = source.size;
    final UploadSession session;
    try {
      session = await _resumableClient.createSession(
        rootDir: folder,
        fileName: name,
        totalSize: total,
        serial: serial,
        conflict: UploadConflictChoice.keepBoth,
      );
    } catch (e) {
      throw _ControllerError(Errors.message(e, 'upload $name'));
    }

    if (session.existing) {
      onProgress(total);
      return toRootDir(session.path ?? joinPath(folder, name));
    }

    var offset = session.offset;
    onProgress(offset);
    var stalledResyncs = 0;

    try {
      while (true) {
        if (_disposed || _cancelled) {
          unawaited(_resumableClient.deleteSession(session.sessionId));
          throw const _ImportCanceled();
        }
        final start = offset < total
            ? offset
            : math.max(0, total - _chunkSizeBytes);
        final end = math.min(start + _chunkSizeBytes, total);

        final outcome = await _resumableClient.putChunk(
          sessionId: session.sessionId,
          source: source,
          start: start,
          end: end,
          totalSize: total,
        );
        switch (outcome) {
          case ChunkAccepted(
            offset: final committed,
            complete: final complete,
            path: final committedPath,
          ):
            offset = committed;
            onProgress(offset);
            if (complete) {
              return toRootDir(committedPath ?? joinPath(folder, name));
            }
          case ChunkOffsetMismatch(offset: final committed):
            if (committed <= offset) {
              stalledResyncs++;
              if (stalledResyncs > UploadConfig.maxChunkAttempts) {
                throw _ControllerError(Errors.couldNot('upload $name'));
              }
            } else {
              stalledResyncs = 0;
            }
            offset = committed;
            onProgress(offset);
          case ChunkSessionGone():
            if (await _resumableClient.wasCanceled(session.sessionId)) {
              throw const _ImportCanceled();
            }
            throw _ControllerError(Errors.couldNot('upload $name'));
          case ChunkRejected():
            throw _ControllerError(Errors.couldNot('upload $name'));
        }
      }
    } on _ImportCanceled {
      rethrow;
    } on _ControllerError {
      rethrow;
    } catch (e) {
      unawaited(_resumableClient.deleteSession(session.sessionId));
      throw _ControllerError(Errors.message(e, 'upload $name'));
    }
  }

  Future<bool> _shouldUseTakeoutImporter({
    required List<String> uploadedPaths,
    required String? serial,
  }) async {
    if (_selectedProviderId == CloudImportProviderId.googleTakeout) {
      return true;
    }
    for (final path in uploadedPaths) {
      final name = _basename(path);
      if (TakeoutImportService.isTakeoutExport(name)) {
        return true;
      }
    }
    if (uploadedPaths.isEmpty) return false;
    try {
      final entries = await _listArchiveEntries(
        uploadedPaths.first,
        serial: serial,
      );
      return looksLikeTakeoutArchive(entries);
    } catch (_) {
      return false;
    }
  }

  Future<void> _runTakeoutImport({
    required List<String> uploadedPaths,
    required String folder,
    required String? serial,
  }) async {
    final remaining = [for (final p in uploadedPaths) toRootDir(p)];
    var destination = '$folder/Google Photos';
    var batchIndex = 0;

    while (remaining.isNotEmpty) {
      if (_disposed) return;
      final firstArchive = remaining.first;
      batchIndex++;
      _progress = CloudImportProgress(
        phase: CloudImportPhase.importing,
        statusLabel: 'Importing Google Takeout export…',
        detailLabel: _basename(firstArchive),
        currentFileIndex: batchIndex,
        totalFiles: uploadedPaths.length,
        fraction: 0,
        usedTakeoutImporter: true,
        destinationFolder: destination,
      );
      _notify();

      final QueuedTakeoutImport queued;
      try {
        queued = await _startTakeoutImport(firstArchive, serial: serial);
      } catch (e) {
        throw _ControllerError(
          Errors.message(e, 'start the Google Takeout import'),
        );
      }

      if (queued.relPath.isNotEmpty) {
        destination = toRootDir(queued.relPath);
      }
      final covered = {
        toRootDir(firstArchive),
        for (final archive in queued.archives) toRootDir(archive),
      };
      remaining.removeWhere(covered.contains);

      await _waitForTakeoutJob(
        jobId: queued.jobId,
        destination: destination,
        archiveCount: queued.archives.isEmpty
            ? uploadedPaths.length
            : queued.archives.length,
      );
      if (_disposed) return;
      _extractedPaths.addAll(covered);
    }

    _progress = CloudImportProgress(
      phase: CloudImportPhase.completed,
      statusLabel: 'Import complete',
      totalFiles: uploadedPaths.length,
      fraction: 1,
      usedTakeoutImporter: true,
      destinationFolder: destination,
      importedArchiveCount: uploadedPaths.length,
    );
    _notify();
  }

  Future<void> _waitForTakeoutJob({
    required int jobId,
    required String destination,
    required int archiveCount,
  }) async {
    final completer = Completer<void>();

    void finishOk() {
      if (!completer.isCompleted) completer.complete();
    }

    void finishError(Object err) {
      if (!completer.isCompleted) completer.completeError(err);
    }

    void handleJob(Job job) {
      if (job.id != jobId || completer.isCompleted) return;
      switch (job.status) {
        case JobStatus.pending:
        case JobStatus.running:
        case JobStatus.unknown:
          _progress = CloudImportProgress(
            phase: CloudImportPhase.importing,
            statusLabel: 'Importing Google Takeout export…',
            detailLabel: archiveCount == 1
                ? 'Preserving capture dates and creating albums'
                : 'Processing $archiveCount archives, preserving dates and albums',
            totalFiles: archiveCount,
            fraction: job.progress.clamp(0, 1).toDouble(),
            usedTakeoutImporter: true,
            destinationFolder: destination,
          );
          _notify();
        case JobStatus.completed:
          finishOk();
        case JobStatus.failed:
          finishError(
            _ControllerError(
              Errors.couldNot('finish the Google Takeout import'),
            ),
          );
        case JobStatus.canceled:
          finishError(const _ImportCanceled());
      }
    }

    Future<void> pollOnce() async {
      if (_disposed || completer.isCompleted) return;
      try {
        final jobs = await _listJobs(kinds: const [JobKinds.takeoutImport]);
        for (final job in jobs) {
          if (job.id == jobId) {
            handleJob(job);
            break;
          }
        }
      } catch (_) {
        // Keep watching SSE / retry on next poll tick.
      }
    }

    _stopJobTracking();
    _eventSub = _events().listen((event) {
      if (event.kind == 'resync') {
        unawaited(pollOnce());
        return;
      }
      final data = event.data;
      if (!event.kind.startsWith('job_') || data is! Map<String, dynamic>) {
        return;
      }
      handleJob(Job.fromJson(data));
    });
    _pollTimer = Timer.periodic(_pollInterval, (_) => unawaited(pollOnce()));
    unawaited(pollOnce());

    try {
      await completer.future;
    } finally {
      _stopJobTracking();
    }
  }

  Future<void> _runStandardExtraction({
    required List<String> uploadedPaths,
    required String folder,
    required String? serial,
  }) async {
    final failedArchives = <String>[];
    String? firstError;
    final total = uploadedPaths.length;

    for (var i = 0; i < total; i++) {
      if (_disposed) return;
      final zipPath = toRootDir(uploadedPaths[i]);
      if (_extractedPaths.contains(zipPath)) continue;

      final name = _basename(zipPath);
      _progress = CloudImportProgress(
        phase: CloudImportPhase.importing,
        statusLabel: 'Extracting archive ${i + 1} of $total…',
        detailLabel: name,
        currentFileIndex: i + 1,
        totalFiles: total,
        fraction: i / total,
        usedTakeoutImporter: false,
        destinationFolder: folder,
        importedArchiveCount: _extractedPaths.length,
      );
      _notify();

      try {
        await _extractFile(zipPath, serial: serial);
        _extractedPaths.add(zipPath);
      } catch (e) {
        failedArchives.add(name);
        firstError ??= Errors.message(e, 'extract $name');
      }
    }

    if (_disposed) return;
    if (failedArchives.isEmpty) {
      _progress = CloudImportProgress(
        phase: CloudImportPhase.completed,
        statusLabel: 'Import complete',
        totalFiles: total,
        fraction: 1,
        usedTakeoutImporter: false,
        destinationFolder: folder,
        importedArchiveCount: _extractedPaths.length,
      );
    } else {
      _progress = CloudImportProgress(
        phase: CloudImportPhase.failed,
        error: firstError ?? Errors.couldNot('extract your archives'),
        totalFiles: total,
        usedTakeoutImporter: false,
        destinationFolder: folder,
        importedArchiveCount: _extractedPaths.length,
        failedArchives: List.unmodifiable(failedArchives),
      );
    }
    _notify();
  }

  void _stopJobTracking() {
    unawaited(_eventSub?.cancel());
    _eventSub = null;
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopJobTracking();
    super.dispose();
  }

  static String _basename(String path) {
    final normalized = toRootDir(path);
    final idx = normalized.lastIndexOf('/');
    return idx < 0 ? normalized : normalized.substring(idx + 1);
  }
}

class _ControllerError implements Exception {
  const _ControllerError(this.userMessage);
  final String userMessage;
}
