import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/cloud_import_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/job.dart';
import 'package:quark/models/takeout_import.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_tree_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

class _FakeChunkSource implements UploadChunkSource {
  _FakeChunkSource(this.size);

  @override
  final int size;

  @override
  DateTime? get lastModified => DateTime.utc(2026, 12, 17);

  bool released = false;

  @override
  Future<http.Response> putRange({
    required Uri uri,
    required Map<String, String> headers,
    required int start,
    required int end,
  }) async => http.Response('{}', 200);

  @override
  void release() {
    released = true;
  }
}

class _FakeResumableClient implements ResumableUploadClient {
  final List<(int start, int end)> chunks = [];
  final List<String> deletedSessions = [];
  String lastRootDir = '';
  String lastFileName = '';
  String? lastSerial;
  Future<void> Function(int start)? onBeforeChunk;

  @override
  Future<UploadSession> createSession({
    required String rootDir,
    required String fileName,
    required int totalSize,
    String? serial,
    UploadConflictChoice? conflict,
    String? sha256,
    String? baseSha256,
    String? group,
    List<String>? groupNames,
  }) async {
    lastRootDir = rootDir;
    lastFileName = fileName;
    lastSerial = serial;
    return const UploadSession(sessionId: 'sess-1', offset: 0);
  }

  @override
  Future<ChunkUploadOutcome> putChunk({
    required String sessionId,
    required UploadChunkSource source,
    required int start,
    required int end,
    required int totalSize,
  }) async {
    if (onBeforeChunk != null) {
      await onBeforeChunk!(start);
    }
    chunks.add((start, end));
    final complete = end >= totalSize;
    return ChunkAccepted(
      offset: end,
      complete: complete,
      path: complete ? '$lastRootDir/$lastFileName' : null,
    );
  }

  @override
  Future<UploadSessionStatus?> getSession(String sessionId) async => null;

  @override
  Future<void> deleteSession(String sessionId) async {
    deletedSessions.add(sessionId);
  }

  @override
  Future<bool> wasCanceled(String sessionId) async => false;
}

PendingUpload _fakeZip(
  String name, {
  int sizeBytes = 1024,
  Future<UploadChunkSource?> Function()? openChunkSource,
}) => PendingUpload(
  relativeDir: '',
  name: name,
  sizeBytes: sizeBytes,
  build: () async => http.MultipartFile.fromBytes(
    'files',
    Uint8List(sizeBytes.clamp(0, 16)),
    filename: name,
  ),
  openChunkSource: openChunkSource,
);

const _internalDrive = StorageDevice(
  name: 'Built-in storage',
  devicePath: '/dev/sda',
  mountPoint: '/data',
  fileSystem: 'ext4',
  totalBytes: 1000000,
  usedBytes: 200000,
  availableBytes: 800000,
  isInternal: true,
  isEnabled: true,
  role: 'default-storage',
);

const _usbDrive = StorageDevice(
  name: 'Passport 2TB',
  devicePath: '/dev/sdb1',
  mountPoint: '/mnt/passport',
  fileSystem: 'ext4',
  totalBytes: 2000000,
  usedBytes: 100000,
  availableBytes: 1900000,
  isInternal: false,
  isEnabled: true,
  serial: 'USB-2TB',
);

FileNode _entry(String name, {bool isDir = false, String? apiPath}) => FileNode(
  name: name,
  size: 10,
  isDir: isDir,
  deviceName: 'Internal',
  devicePath: '',
  deviceSerial: '',
  dirPath: apiPath ?? name,
);

void main() {
  final fixedNow = DateTime(2026, 12, 17, 10, 15);

  group('looksLikeTakeoutArchive', () {
    test('detects Takeout/ root directory', () {
      expect(looksLikeTakeoutArchive([_entry('Takeout', isDir: true)]), isTrue);
      expect(
        looksLikeTakeoutArchive([
          _entry('photo.jpg', apiPath: 'Takeout/Google Photos/photo.jpg'),
        ]),
        isTrue,
      );
    });

    test('detects supplemental-metadata.json sidecars', () {
      expect(
        looksLikeTakeoutArchive([
          _entry('IMG_001.jpg'),
          _entry('IMG_001.jpg.supplemental-metadata.json'),
        ]),
        isTrue,
      );
    });

    test('detects plain .json sidecars paired with photos', () {
      expect(
        looksLikeTakeoutArchive([
          _entry('IMG_001.jpg'),
          _entry('IMG_001.jpg.json'),
        ]),
        isTrue,
      );
    });

    test('returns false for ordinary archive structures', () {
      expect(
        looksLikeTakeoutArchive([
          _entry('Documents', isDir: true),
          _entry('Photos', isDir: true),
          _entry('config.json'),
          _entry('beach.jpg'),
        ]),
        isFalse,
      );
    });
  });

  group('CloudImportController wizard state & validation', () {
    test('builds dated default folder names and tracks user edits', () {
      final controller = CloudImportController(now: () => fixedNow);
      addTearDown(controller.dispose);

      controller.selectProvider(CloudImportProviderId.googleTakeout);
      expect(controller.targetFolderName, 'Google Takeout 2026-12-17');

      controller.selectProvider(CloudImportProviderId.oneDrive);
      expect(controller.targetFolderName, 'OneDrive 2026-12-17');

      controller.setTargetFolderName('Custom Archive');
      controller.selectProvider(CloudImportProviderId.dropbox);
      expect(controller.targetFolderName, 'Custom Archive');
    });

    test(
      'loads drives when entering step 3 and defaults to internal drive',
      () async {
        final controller = CloudImportController(
          listDevices: () async => const [_usbDrive, _internalDrive],
          now: () => fixedNow,
          isAdmin: () => true,
        );
        addTearDown(controller.dispose);

        controller.selectProvider(CloudImportProviderId.appleICloud);
        controller.nextStep();
        expect(controller.step, CloudImportStep.instructions);

        controller.nextStep();
        expect(controller.step, CloudImportStep.upload);
        await Future<void>.delayed(Duration.zero);

        expect(controller.drives, hasLength(2));
        expect(controller.selectedDriveSerial, '');
      },
    );

    test('filters non-zip files, warns clearly, and deduplicates', () {
      final controller = CloudImportController(now: () => fixedNow);
      addTearDown(controller.dispose);

      controller.addPendingUploads([
        _fakeZip('part1.zip', sizeBytes: 100),
        _fakeZip('notes.txt', sizeBytes: 50),
        _fakeZip('PART1.ZIP', sizeBytes: 100),
        _fakeZip('part2.zip', sizeBytes: 200),
      ]);

      expect(controller.files.map((f) => f.name), ['part1.zip', 'part2.zip']);
      expect(controller.fileWarning, Errors.notZipArchives(1));

      controller.removeFile(controller.files.first.id);
      expect(controller.files.map((f) => f.name), ['part2.zip']);
    });

    test('rejects invalid destination folder names before uploading', () async {
      final controller = CloudImportController(now: () => fixedNow);
      addTearDown(controller.dispose);

      controller.selectProvider(CloudImportProviderId.dropbox);
      controller.addPendingUploads([_fakeZip('dropbox.zip')]);
      controller.setTargetFolderName('../escape');
      await controller.startImport();

      expect(controller.step, CloudImportStep.chooseProvider);
      expect(controller.validationError, Errors.invalidImportFolderName);
    });
  });

  // #5140: only an admin may write the top of a drive, and a home is on
  // built-in storage alone.
  group('CloudImportController for an account that is not an admin', () {
    CloudImportController member({
      void Function(String path, String name, String? serial)? onFolder,
      void Function(String path, String? serial)? onUpload,
      void Function(String path)? onExtract,
    }) => CloudImportController(
      listDevices: () async => const [_usbDrive, _internalDrive],
      isAdmin: () => false,
      currentUsername: () => 'ada',
      createFolder: (path, name, {serial}) async =>
          onFolder?.call(path, name, serial),
      uploadWhole:
          (
            uploadPath,
            files, {
            serial,
            overwrite = false,
            keepBoth = false,
          }) async {
            onUpload?.call(uploadPath, serial);
            return ['$uploadPath/${files.first.filename}'];
          },
      listArchiveEntries: (filePath, {subPath = '', serial}) async => [
        _entry('IMG_001.HEIC'),
      ],
      extractFile: (filePath, {serial}) async => onExtract?.call(filePath),
      now: () => fixedNow,
    );

    test('is offered built-in storage alone', () async {
      final controller = member();
      addTearDown(controller.dispose);

      await controller.loadDrives();

      expect(controller.drives.map((d) => d.serial), ['']);
      expect(controller.selectedDriveSerial, '');
    });

    test('imports into its home', () async {
      final folders = <(String, String, String?)>[];
      final uploads = <(String, String?)>[];
      final extracted = <String>[];
      final controller = member(
        onFolder: (path, name, serial) => folders.add((path, name, serial)),
        onUpload: (path, serial) => uploads.add((path, serial)),
        onExtract: extracted.add,
      );
      addTearDown(controller.dispose);

      controller.selectProvider(CloudImportProviderId.dropbox);
      await controller.loadDrives();
      controller.addPendingUploads([_fakeZip('dropbox.zip')]);
      await controller.startImport();

      expect(folders, [('/users/ada', 'Dropbox 2026-12-17', null)]);
      expect(uploads, [('users/ada/Dropbox 2026-12-17', null)]);
      expect(extracted, ['users/ada/Dropbox 2026-12-17/dropbox.zip']);
      expect(controller.progress.phase, CloudImportPhase.completed);
      expect(
        controller.progress.destinationFolder,
        'users/ada/Dropbox 2026-12-17',
      );
    });
  });

  group('CloudImportController Takeout dispatch & job watching', () {
    test(
      'dispatches Google Takeout through TakeoutImportService and tracks SSE job',
      () async {
        final events = StreamController<FileEvent>.broadcast();
        addTearDown(events.close);
        final createdFolders = <(String, String, String?)>[];
        final uploadedFolders = <String>[];
        final startedArchives = <(String, String?)>[];
        var extractCalls = 0;

        final controller = CloudImportController(
          listDevices: () async => const [_internalDrive, _usbDrive],
          createFolder: (path, name, {serial}) async {
            createdFolders.add((path, name, serial));
          },
          uploadWhole:
              (
                uploadPath,
                files, {
                serial,
                overwrite = false,
                keepBoth = false,
              }) async {
                uploadedFolders.add(uploadPath);
                return ['$uploadPath/${files.first.filename}'];
              },
          startTakeoutImport: (archivePath, {serial}) async {
            startedArchives.add((archivePath, serial));
            return const QueuedTakeoutImport(
              jobId: 42,
              deviceSerial: '',
              relPath: 'Google Takeout 2026-12-17/Google Photos',
              archives: [
                'Google Takeout 2026-12-17/takeout-20261217T100000Z-001.zip',
                'Google Takeout 2026-12-17/takeout-20261217T100000Z-002.zip',
              ],
            );
          },
          extractFile: (path, {serial}) async => extractCalls++,
          listJobs: ({required kinds}) async => const [],
          events: () => events.stream,
          now: () => fixedNow,
        );
        addTearDown(controller.dispose);

        controller.selectProvider(CloudImportProviderId.googleTakeout);
        controller.addPendingUploads([
          _fakeZip('takeout-20261217T100000Z-001.zip', sizeBytes: 500),
          _fakeZip('takeout-20261217T100000Z-002.zip', sizeBytes: 500),
        ]);

        final run = controller.startImport();
        await Future<void>.delayed(const Duration(milliseconds: 10));

        expect(controller.progress.phase, CloudImportPhase.importing);
        expect(controller.progress.usedTakeoutImporter, isTrue);

        events.add(
          FileEvent(
            kind: 'job_progress',
            path: '',
            data: {
              'id': 42,
              'kind': JobKinds.takeoutImport,
              'name': 'Import Google Photos',
              'status': 'running',
              'progress': 0.65,
              'createdAt': '2026-12-17T10:15:00Z',
            },
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(controller.progress.fraction, closeTo(0.65, 0.001));

        events.add(
          FileEvent(
            kind: 'job_completed',
            path: '',
            data: {
              'id': 42,
              'kind': JobKinds.takeoutImport,
              'name': 'Import Google Photos',
              'status': 'completed',
              'progress': 1.0,
              'createdAt': '2026-12-17T10:15:00Z',
            },
          ),
        );
        await run;

        expect(createdFolders, [('', 'Google Takeout 2026-12-17', null)]);
        expect(uploadedFolders, [
          'Google Takeout 2026-12-17',
          'Google Takeout 2026-12-17',
        ]);
        // Only one Takeout job started because sibling archives are covered.
        expect(startedArchives, hasLength(1));
        expect(extractCalls, 0);
        expect(controller.progress.phase, CloudImportPhase.completed);
        expect(
          controller.progress.destinationFolder,
          'Google Takeout 2026-12-17/Google Photos',
        );
        expect(controller.progress.importedArchiveCount, 2);
      },
    );

    test(
      'auto-detects Google Takeout structure via listArchiveEntries even on otherZip',
      () async {
        final startedArchives = <String>[];
        var extractCalls = 0;

        final controller = CloudImportController(
          createFolder: (path, name, {serial}) async {},
          uploadWhole:
              (
                uploadPath,
                files, {
                serial,
                overwrite = false,
                keepBoth = false,
              }) async => ['$uploadPath/${files.first.filename}'],
          listArchiveEntries: (filePath, {subPath = '', serial}) async => [
            _entry('Takeout', isDir: true),
          ],
          startTakeoutImport: (archivePath, {serial}) async {
            startedArchives.add(archivePath);
            return QueuedTakeoutImport(
              jobId: 99,
              deviceSerial: '',
              relPath: 'Cloud Import 2026-12-17/Google Photos',
              archives: [archivePath],
            );
          },
          extractFile: (path, {serial}) async => extractCalls++,
          // Completes via JobsService poll fallback with no SSE events.
          listJobs: ({required kinds}) async => [
            Job(
              id: 99,
              kind: JobKinds.takeoutImport,
              name: 'Import Google Photos',
              status: JobStatus.completed,
              progress: 1,
              createdAt: fixedNow,
            ),
          ],
          events: () => const Stream<FileEvent>.empty(),
          now: () => fixedNow,
          pollInterval: const Duration(milliseconds: 10),
        );
        addTearDown(controller.dispose);

        controller.selectProvider(CloudImportProviderId.otherZip);
        controller.addPendingUploads([_fakeZip('renamed-export.zip')]);

        await controller.startImport();

        expect(startedArchives, ['Cloud Import 2026-12-17/renamed-export.zip']);
        expect(extractCalls, 0);
        expect(controller.progress.phase, CloudImportPhase.completed);
        expect(controller.progress.usedTakeoutImporter, isTrue);
      },
    );

    test('reports failure when Takeout job fails', () async {
      final controller = CloudImportController(
        createFolder: (path, name, {serial}) async {},
        uploadWhole:
            (
              uploadPath,
              files, {
              serial,
              overwrite = false,
              keepBoth = false,
            }) async => ['$uploadPath/${files.first.filename}'],
        startTakeoutImport: (archivePath, {serial}) async =>
            QueuedTakeoutImport(
              jobId: 7,
              deviceSerial: '',
              relPath: 'Google Takeout 2026-12-17/Google Photos',
              archives: [archivePath],
            ),
        listJobs: ({required kinds}) async => [
          Job(
            id: 7,
            kind: JobKinds.takeoutImport,
            name: 'Import Google Photos',
            status: JobStatus.failed,
            progress: 0.4,
            createdAt: fixedNow,
          ),
        ],
        events: () => const Stream<FileEvent>.empty(),
        now: () => fixedNow,
        pollInterval: const Duration(milliseconds: 10),
      );
      addTearDown(controller.dispose);

      controller.selectProvider(CloudImportProviderId.googleTakeout);
      controller.addPendingUploads([_fakeZip('takeout-20261217-001.zip')]);

      await controller.startImport();

      expect(controller.progress.phase, CloudImportPhase.failed);
      expect(
        controller.progress.error,
        Errors.couldNot('finish the Google Takeout import'),
      );
    });
  });

  group('CloudImportController non-Takeout extraction & chunked uploads', () {
    test(
      'extracts non-Takeout archives in order and retries only failed archives',
      () async {
        final extracted = <String>[];
        var uploadedCount = 0;
        var failSecondOnce = true;

        final controller = CloudImportController(
          listDevices: () async => const [_internalDrive, _usbDrive],
          createFolder: (path, name, {serial}) async {},
          uploadWhole:
              (
                uploadPath,
                files, {
                serial,
                overwrite = false,
                keepBoth = false,
              }) async {
                uploadedCount++;
                return ['$uploadPath/${files.first.filename}'];
              },
          listArchiveEntries: (filePath, {subPath = '', serial}) async => [
            _entry('Documents', isDir: true),
            _entry('IMG_001.HEIC'),
          ],
          extractFile: (filePath, {serial}) async {
            if (filePath.endsWith('part-2.zip') && failSecondOnce) {
              failSecondOnce = false;
              throw const ApiException(500, 'extract');
            }
            extracted.add(filePath);
          },
          now: () => fixedNow,
        );
        addTearDown(controller.dispose);

        controller.selectProvider(CloudImportProviderId.appleICloud);
        controller.selectDrive('USB-2TB');
        controller.addPendingUploads([
          _fakeZip('part-1.zip', sizeBytes: 100),
          _fakeZip('part-2.zip', sizeBytes: 200),
          _fakeZip('part-3.zip', sizeBytes: 300),
        ]);

        await controller.startImport();

        // Part 1 and 3 extracted and preserved; part 2 failed.
        expect(extracted, [
          'Apple iCloud 2026-12-17/part-1.zip',
          'Apple iCloud 2026-12-17/part-3.zip',
        ]);
        expect(uploadedCount, 3);
        expect(controller.progress.phase, CloudImportPhase.failed);
        expect(controller.progress.importedArchiveCount, 2);
        expect(controller.progress.failedArchives, ['part-2.zip']);

        // Retrying does not re-upload or re-extract already-finished archives.
        await controller.startImport();
        expect(uploadedCount, 3);
        expect(extracted, [
          'Apple iCloud 2026-12-17/part-1.zip',
          'Apple iCloud 2026-12-17/part-3.zip',
          'Apple iCloud 2026-12-17/part-2.zip',
        ]);
        expect(controller.progress.phase, CloudImportPhase.completed);
        expect(controller.progress.importedArchiveCount, 3);
      },
    );

    test(
      'streams large archives via ResumableUploadClient with byte progress',
      () async {
        final resumable = _FakeResumableClient();
        final chunkSource = _FakeChunkSource(250);
        final observedBytes = <int>[];
        final extracted = <String>[];

        final controller = CloudImportController(
          createFolder: (path, name, {serial}) async {},
          resumableClient: resumable,
          listArchiveEntries: (filePath, {subPath = '', serial}) async => [
            _entry('Work', isDir: true),
          ],
          extractFile: (filePath, {serial}) async => extracted.add(filePath),
          now: () => fixedNow,
          chunkSizeBytes: 100,
          chunkedThresholdBytes: 100,
        );
        addTearDown(controller.dispose);
        controller.addListener(() {
          if (controller.progress.phase == CloudImportPhase.uploading) {
            observedBytes.add(controller.progress.bytesUploaded);
          }
        });

        controller.selectProvider(CloudImportProviderId.oneDrive);
        controller.addPendingUploads([
          _fakeZip(
            'onedrive-big.zip',
            sizeBytes: 250,
            openChunkSource: () async => chunkSource,
          ),
        ]);

        await controller.startImport();

        expect(resumable.chunks, [(0, 100), (100, 200), (200, 250)]);
        expect(chunkSource.released, isTrue);
        expect(observedBytes, containsAllInOrder([0, 100, 200, 250]));
        expect(extracted, ['OneDrive 2026-12-17/onedrive-big.zip']);
        expect(controller.progress.phase, CloudImportPhase.completed);
      },
    );

    test('canceling during chunked upload drops the session cleanly', () async {
      final resumable = _FakeResumableClient();
      final chunkSource = _FakeChunkSource(300);

      late final CloudImportController controller;
      resumable.onBeforeChunk = (start) async {
        if (start == 100) controller.cancelImport();
      };

      controller = CloudImportController(
        createFolder: (path, name, {serial}) async {},
        resumableClient: resumable,
        now: () => fixedNow,
        chunkSizeBytes: 100,
        chunkedThresholdBytes: 100,
      );
      addTearDown(controller.dispose);

      controller.selectProvider(CloudImportProviderId.dropbox);
      controller.addPendingUploads([
        _fakeZip(
          'dropbox-big.zip',
          sizeBytes: 300,
          openChunkSource: () async => chunkSource,
        ),
      ]);

      await controller.startImport();

      expect(resumable.deletedSessions, ['sess-1']);
      expect(controller.progress.phase, CloudImportPhase.failed);
      expect(controller.progress.error, Errors.cloudImportCanceled);
    });
  });
}
