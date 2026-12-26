import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/photo_backup_device.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/photo_backup_service.dart';
import 'package:quark/services/photo_hashes_service.dart';

import '../support/fake_quark_http.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useFakeQuark();

  test('knownHashesStatus parses known, unavailable, indexComplete, and '
      'hashEpoch', () async {
    answer(200, {
      'known': ['aaa'],
      'unavailable': ['bbb'],
      'indexComplete': false,
      'hashEpoch': 17,
    });

    final res = await PhotoHashesService.knownHashesStatus(['aaa', 'bbb']);

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/photos/known-hashes');
    expect(res.known, {'aaa'});
    expect(res.unavailable, {'bbb'});
    expect(res.indexComplete, isFalse);
    expect(res.hashEpoch, 17);
  });

  test(
    'knownHashesStatusBatched splits > 1000 hashes and merges fields',
    () async {
      final hashes = [for (var i = 0; i < 1005; i++) 'h-$i'];
      var calls = 0;
      final res = await PhotoHashesService.knownHashesStatusBatched(
        hashes,
        knownHashesStatus: (batch) async {
          calls++;
          return BackupHashesResult(
            known: {batch.first},
            unavailable: {batch.last},
            indexComplete: calls == 1,
            hashEpoch: calls * 10,
          );
        },
      );

      expect(calls, 2);
      expect(res.known, {'h-0', 'h-1000'});
      expect(res.unavailable, {'h-999', 'h-1004'});
      expect(res.indexComplete, isFalse);
      expect(res.hashEpoch, 20);
    },
  );

  test('PhotoBackupService.listStatus and reportLibrary exchange extended '
      'per-phone status fields', () async {
    answer(204, '');
    await PhotoBackupService.reportLibrary(
      'phone-3701',
      'ios',
      DeviceLibrary(
        access: BackupLibraryAccess.full,
        count: 4250,
        safeCount: 4212,
        pendingCount: 38,
        failedCount: 0,
        waitingICloudCount: 0,
        removedOnQuarkCount: 0,
        newestSafeAt: DateTime.utc(2026, 12, 24, 1),
      ),
      label: "Mom's iPhone",
      backupEnabled: true,
      targetSerial: 'USB-1',
      lastFinishedAt: DateTime.utc(2026, 12, 24, 2),
    );
    final sent = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(sent['label'], "Mom's iPhone");
    expect(sent['backupEnabled'], isTrue);
    expect(sent['targetSerial'], 'USB-1');
    final sentLib = sent['library'] as Map<String, dynamic>;
    expect(sentLib['access'], 'full');
    expect(sentLib['safeCount'], 4212);
    expect(sentLib['pendingCount'], 38);

    answer(200, {
      'library': {
        'indexComplete': true,
        'hashEpoch': 55,
        'offlineDrives': ['USB-1'],
      },
      'devices': [
        {
          'id': 'phone-3701',
          'label': "Mom's iPhone",
          'platform': 'ios',
          'backupEnabled': true,
          'targetSerial': 'USB-1',
          'targetDriveOnline': false,
          'photoCount': 4210,
          'deletedSinceReport': 2,
          'library': {
            'access': 'full',
            'count': 4250,
            'safeCount': 4212,
            'pendingCount': 38,
            'checkedAt': '2026-12-24T02:00:00Z',
          },
        },
      ],
    });
    final listed = await PhotoBackupService.listStatus();
    expect(listed.library.hashEpoch, 55);
    expect(listed.library.offlineDrives, ['USB-1']);
    final d = listed.devices.single;
    expect(d.label, "Mom's iPhone");
    expect(d.targetDriveOnline, isFalse);
    expect(d.deletedSinceReport, 2);
    expect(d.library?.access, BackupLibraryAccess.full);
    expect(d.library?.safeCount, 4212);
    expect(d.library?.pendingCount, 38);
  });

  test('knownHashesStatusBatched handles 100,000 hashes in 100 bounded '
      'requests with progress callbacks within budget', () async {
    const total = 100000;
    final hashes = [
      for (var i = 0; i < total; i++) i.toRadixString(16).padLeft(64, '0'),
    ];
    final batchSizes = <int>[];
    final progressTicks = <(int, int)>[];

    final watch = Stopwatch()..start();
    final res = await PhotoHashesService.knownHashesStatusBatched(
      hashes,
      knownHashesStatus: (batch) async {
        batchSizes.add(batch.length);
        return BackupHashesResult(
          known: batch.toSet(),
          indexComplete: true,
          hashEpoch: 100,
        );
      },
      onProgress: (checked, totalCount) =>
          progressTicks.add((checked, totalCount)),
    );
    watch.stop();

    expect(batchSizes, hasLength(100));
    expect(
      batchSizes.every(
        (size) => size <= PhotoHashesService.maxHashesPerRequest,
      ),
      isTrue,
    );
    expect(res.known, hasLength(total));
    expect(progressTicks.first, (0, total));
    expect(progressTicks.last, (total, total));
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('PhotoBackupService.listStatus parses per-library summary and shared '
      'albums', () async {
    answer(200, {
      'library': {
        'indexComplete': false,
        'indexIndexed': 8400,
        'indexTotal': 12100,
        'hashEpoch': 88,
        'offlineDrives': <String>[],
        'totalItems': 12100,
        'sharedLibraryEnabled': true,
        'sharedLibraryItems': 4000,
        'libraries': [
          {
            'id': 'personal',
            'name': 'Personal library',
            'kind': 'personal',
            'itemCount': 8100,
          },
          {
            'id': 'shared_library',
            'name': 'Shared library',
            'kind': 'shared_library',
            'itemCount': 4000,
          },
          {
            'id': 'album:42',
            'name': 'Summer trip',
            'kind': 'shared_album',
            'itemCount': 260,
            'ownerUsername': 'bob',
          },
        ],
      },
      'devices': <Map<String, dynamic>>[],
    });

    final res = await PhotoBackupService.listStatus();
    expect(res.library.indexComplete, isFalse);
    expect(res.library.indexIndexed, 8400);
    expect(res.library.indexTotal, 12100);
    expect(res.library.sharedLibraryEnabled, isTrue);
    expect(res.library.sharedLibraryItems, 4000);
    expect(res.library.libraries, hasLength(3));
    expect(res.library.libraries.last.kind, BackupLibraryKind.sharedAlbum);
    expect(res.library.libraries.last.ownerUsername, 'bob');
  });
}
