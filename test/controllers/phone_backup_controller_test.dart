import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/device_pairing_store.dart';
import 'package:quark/services/phone_backup_background.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  late _Phone phone;
  late _Quark quark;
  late InMemoryPhoneBackupLedger ledger;
  late InMemoryUploadSessionStore sessions;
  late PhoneBackupSettings settings;
  late DateTime now;

  setUp(() {
    phone = _Phone();
    quark = _Quark();
    ledger = InMemoryPhoneBackupLedger();
    sessions = InMemoryUploadSessionStore();
    settings = const PhoneBackupSettings(
      enabled: true,
      serial: '',
      phoneName: 'Pixel 8',
    );
    now = DateTime(2026, 12, 2, 9);
  });

  PhoneBackupController build({
    PhoneBackupBackground? background,
    PhoneBackupAccount? Function()? account,
    Future<PhoneBackupLedger> Function(String accountKey)? openLedger,
    Future<List<PhoneBackupAsset>> Function()? listAssets,
    Future<PhoneBackupOpened> Function(PhoneBackupAsset asset)? openAsset,
    Future<List<StorageDevice>> Function()? listDevices,
    Future<bool> Function()? isOnWifi,
    Future<PhoneBackupDownload> Function(
      PhoneBackupAsset asset, {
      required Future<void> canceled,
    })?
    downloadAsset,
    Duration chunkRetryBackoff = Duration.zero,
    bool signInUnreadable = false,
    bool isAdmin = true,
    _Connection? connection,
    Future<void> Function()? connectForWake,
    Future<void> Function()? disconnectAfterWake,
    int openHandOffMinBytes = _bigFile,
    bool autoDispose = true,
  }) {
    final controller = PhoneBackupController(
      connectionChanges: connection,
      connectionMode: connection == null ? null : () => connection.mode,
      connectionSettled: connection == null ? null : () => connection.settled,
      connectForWake: connectForWake ?? () async {},
      disconnectAfterWake: disconnectAfterWake ?? () async {},
      isCharging: () async => phone.charging,
      askNotifications: () async => phone.notificationRequests++,
      // Tests run as Android, where the real channel would now answer.
      background:
          background ??
          (_Background()
            ..isAvailable = false
            ..canHandOff = false),
      client: quark,
      knownHashes: quark.knownHashes,
      setModifiedTime: quark.setModifiedTime,
      access: ({bool request = false}) async {
        if (request) phone.accessRequests++;
        return phone.access;
      },
      chooseAllowedPhotos: () async => phone.pickerOpened++,
      listAssets: listAssets ?? phone.list,
      openAsset: openAsset ?? phone.open,
      downloadAsset: downloadAsset ?? phone.download,
      isOnWifi: isOnWifi ?? () async => phone.onWifi,
      deviceModel: () async => phone.model,
      listDevices: listDevices ?? () async => quark.devices,
      resolveSerial: ({required pick, bool chooseDevice = false}) async =>
          (await pick(const [], _target, null))?.serial,
      openLedger: openLedger ?? (_) async => ledger,
      openSessions: (_) async => sessions,
      loadSettings: (_) async => settings,
      saveSettings: (_, saved) async => settings = saved,
      getSharedLibrary: () async {
        quark.sharedLibraryAsked++;
        if (quark.sharedLibraryError case final error?) throw error;
        return quark.sharedLibrary;
      },
      account: account ?? () => (key: 'quark-ada', home: '/users/ada'),
      signInUnreadable: () => signInUnreadable,
      isAdmin: () => isAdmin,
      isSupported: () => true,
      now: () => now,
      chunkSizeBytes: 4,
      chunkRetryBackoff: chunkRetryBackoff,
      handOffMinBytes: _bigFile,
      openHandOffMinBytes: openHandOffMinBytes,
      handOffCheckEvery: const Duration(milliseconds: 1),
      iCloudCheckEvery: const Duration(milliseconds: 1),
    );
    if (autoDispose) addTearDown(controller.dispose);
    return controller;
  }

  test('a first run uploads everything the Quark does not know', () async {
    phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
    phone.add('b', name: 'VID_0002.MP4', created: DateTime(2025, 11, 30));
    final controller = build();

    await controller.run();

    expect(quark.landed, {
      'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.HEIC': 'sha-a',
      'users/ada/Phone backup/Pixel 8/2025/11/VID_0002.MP4': 'sha-b',
    });
    expect(quark.created.map((s) => s.sha256), ['sha-a', 'sha-b']);
    expect(
      quark.created.map((s) => s.conflict),
      everyElement(UploadConflictChoice.keepBoth),
    );
    final entry = ledger.entry('a', PhoneBackupFile.mainPart)!;
    expect(entry.sha256, 'sha-a');
    expect(entry.size, 10);
    expect(entry.path, 'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.HEIC');
    expect(controller.status.phase, PhoneBackupPhase.finished);
    expect(controller.status.total, 2);
    expect(controller.status.backedUp, 2);
    expect(controller.status.failed, 0);
    expect(phone.released, 4, reason: 'opened to hash, then to upload');
  });

  test('a second run uploads nothing and hashes nothing', () async {
    phone.add('a');
    phone.add('b');
    final controller = build();
    await controller.run();
    final sent = quark.created.length;
    final hashed = phone.hashed;

    await controller.run();

    expect(quark.created, hasLength(sent));
    expect(phone.hashed, hashed);
    expect(
      quark.asked,
      hasLength(2),
      reason: 'second run reconciles held hashes',
    );
    expect(quark.asked[1], unorderedEquals(['sha-a', 'sha-b']));
    expect(controller.status.backedUp, 2);
    expect(controller.status.phase, PhoneBackupPhase.finished);
  });

  test(
    'a hash the Quark already knows is recorded without uploading',
    () async {
      phone.add('a');
      phone.add('b');
      quark.known.add('sha-a');
      final controller = build();

      await controller.run();

      expect(quark.created.map((s) => s.sha256), ['sha-b']);
      final entry = ledger.entry('a', PhoneBackupFile.mainPart)!;
      expect(entry.sha256, 'sha-a');
      expect(entry.path, isEmpty);
      expect(controller.status.backedUp, 2);
    },
  );

  test('an edited asset uploads again as a new file', () async {
    phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
    final controller = build();
    await controller.run();

    phone.add(
      'a',
      name: 'IMG_0001.HEIC',
      created: DateTime(2024, 3, 9),
      modified: DateTime(2026, 6, 1),
      sha: 'sha-a-edited',
    );
    await controller.run();

    expect(quark.landed, {
      'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.HEIC': 'sha-a',
      'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001 (1).HEIC':
          'sha-a-edited',
    });
    expect(
      ledger.entry('a', PhoneBackupFile.mainPart)!.modified,
      DateTime(2026, 6, 1),
    );
  });

  test('a checksum mismatch is retried once', () async {
    phone.add('a');
    quark.mismatches = 1;
    final controller = build();

    await controller.run();

    expect(quark.created, hasLength(2));
    expect(quark.landed.values, ['sha-a']);
    expect(controller.status.failed, 0);
    expect(controller.status.backedUp, 1);
  });

  test('a second checksum mismatch fails the file', () async {
    phone.add('a');
    quark.mismatches = 2;
    final controller = build();

    await controller.run();

    expect(quark.created, hasLength(2));
    expect(quark.landed, isEmpty);
    expect(ledger.entries, isEmpty);
    expect(controller.status.failed, 1);
    expect(controller.status.backedUp, 0);
    expect(controller.status.phase, PhoneBackupPhase.finished);
  });

  test('Wi-Fi only blocks a run on a mobile connection', () async {
    phone.add('a');
    phone.onWifi = false;
    final controller = build();

    await controller.run();

    expect(phone.listed, 0);
    expect(quark.created, isEmpty);
    expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);

    await controller.setWifiOnly(false);
    await pumpEventQueue();

    expect(quark.landed, hasLength(1));
    expect(controller.status.phase, PhoneBackupPhase.finished);
  });

  test('leaving Wi-Fi in the middle of a file stops it there', () async {
    phone.add('a');
    final controller = build();
    quark.onChunk = (start) {
      if (start == 4) phone.onWifi = false;
    };

    await controller.run();

    expect(quark.chunkStarts, [0, 4]);
    expect(quark.landed, isEmpty);
    expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
    expect(controller.status.failed, 0);

    phone.onWifi = true;
    quark.onChunk = null;
    await controller.run();

    expect(quark.created, hasLength(1), reason: 'the same session carries on');
    expect(quark.chunkStarts, [0, 4, 8]);
    expect(quark.landed.values, ['sha-a']);
  });

  test(
    'dropping Wi-Fi mid-chunk does not retry over mobile data (#4734)',
    () async {
      phone.add('a');
      final offWifiChunks = <int>[];
      var dropped = false;
      final controller = build();
      quark.beforeChunk = (start) {
        if (!phone.onWifi) offWifiChunks.add(start);
        if (start == 4 && !dropped) {
          dropped = true;
          phone.onWifi = false;
          throw http.ClientException('connection lost');
        }
      };

      await controller.run();

      expect(offWifiChunks, isEmpty);
      expect(quark.chunkStarts, [0]);
      expect(quark.landed, isEmpty);
      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
      expect(controller.status.failed, 0);

      phone.onWifi = true;
      quark.beforeChunk = null;
      await controller.run();

      expect(
        quark.created,
        hasLength(1),
        reason: 'the same session carries on',
      );
      expect(quark.chunkStarts, [0, 4, 8]);
      expect(quark.landed.values, ['sha-a']);
      expect(controller.status.phase, PhoneBackupPhase.finished);
    },
  );

  test(
    'leaving Wi-Fi during retry backoff stops before retrying over mobile data (#4734)',
    () async {
      phone.add('a');
      final offWifiChunks = <int>[];
      var failedOnce = false;
      var dropNextCheck = false;
      final controller = build(
        isOnWifi: () async {
          final current = phone.onWifi;
          if (dropNextCheck) {
            dropNextCheck = false;
            phone.onWifi = false;
          }
          return current;
        },
      );
      quark.beforeChunk = (start) {
        if (!phone.onWifi) offWifiChunks.add(start);
        if (start == 4 && !failedOnce) {
          failedOnce = true;
          dropNextCheck = true;
          throw http.ClientException('transient drop');
        }
      };

      await controller.run();

      expect(offWifiChunks, isEmpty);
      expect(quark.chunkStarts, [0]);
      expect(quark.landed, isEmpty);
      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
      expect(controller.status.failed, 0);
    },
  );

  test(
    'leaving Wi-Fi before reopening a forgotten session does not create a session over mobile data (#4734)',
    () async {
      phone.add('a');
      var offWifiSessions = 0;
      final controller = build();
      quark.beforeCreateSession = () {
        if (!phone.onWifi) offWifiSessions++;
      };
      quark.beforeChunk = (start) {
        if (start == 4) {
          quark.forgetSessionsOnce = true;
          phone.onWifi = false;
        }
      };

      await controller.run();

      expect(offWifiSessions, 0);
      expect(quark.created, hasLength(1));
      expect(quark.landed, isEmpty);
      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
    },
  );

  test('turning backup off stops the run', () async {
    // Two files upload at a time, so the third is the one that must not
    // start once the first has landed and backup is off.
    phone.add('a');
    phone.add('b');
    phone.add('c');
    final controller = build();
    quark.onLanded = () =>
        controller.setEnabled(false, pick: (_, _, _) async => null);

    await controller.run();

    expect(settings.enabled, isFalse);
    expect(quark.landed.values, isNot(contains('sha-c')));
    expect(ledger.entry('c', PhoneBackupFile.mainPart), isNull);
  });

  test('an interrupted upload resumes where the Quark has it', () async {
    phone.add('a');
    quark.dropChunksFrom = 4;
    final controller = build();

    await controller.run();

    expect(controller.status.phase, PhoneBackupPhase.interrupted);
    expect(controller.status.failed, 0);
    expect(ledger.entries, isEmpty);
    expect(quark.landed, isEmpty);

    quark.dropChunksFrom = null;
    quark.chunkStarts.clear();
    await controller.run();

    expect(quark.created, hasLength(1), reason: 'the same session carries on');
    expect(quark.chunkStarts, [4, 8]);
    expect(quark.landed.values, ['sha-a']);
    expect(controller.status.phase, PhoneBackupPhase.finished);
    expect(controller.status.backedUp, 1);
  });

  test('a session the Quark forgot starts the file again', () async {
    phone.add('a');
    quark.forgetSessionsOnce = true;
    final controller = build();

    await controller.run();

    expect(quark.created, hasLength(2));
    expect(quark.landed.values, ['sha-a']);
  });

  test('a Live Photo uploads its still and its video under one name', () async {
    phone.add(
      'a',
      name: 'IMG_0001.HEIC',
      liveName: 'IMG_0001.MOV',
      created: DateTime(2024, 3, 9),
    );
    quark.landed['users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.HEIC'] =
        'someone-else';
    final controller = build();

    await controller.run();

    expect(
      quark.landed.keys,
      containsAll([
        'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001 (1).HEIC',
        'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001 (1).MOV',
      ]),
    );
    expect(ledger.entry('a', PhoneBackupFile.livePart), isNotNull);
    expect(controller.status.backedUp, 1);
  });

  test(
    'a Live Photo sends its still and video as one group, never overwriting',
    () async {
      phone.add(
        'a',
        name: 'IMG_0001.HEIC',
        liveName: 'IMG_0001.MOV',
        created: DateTime(2024, 3, 9),
      );
      // Only the video's name is taken: the still moves with it (#4212).
      quark.landed['users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.MOV'] =
          'someone-else';
      final controller = build();

      await controller.run();

      expect(quark.created, hasLength(2));
      for (final session in quark.created) {
        expect(session.group, 'live:a');
        expect(session.groupNames, ['IMG_0001.HEIC', 'IMG_0001.MOV']);
        expect(session.conflict, UploadConflictChoice.keepBoth);
      }
      expect(
        quark.landed.keys,
        containsAll([
          'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001 (1).HEIC',
          'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001 (1).MOV',
        ]),
      );
    },
  );

  test('a photo that is not a Live Photo is sent in no group', () async {
    phone.add('a');
    final controller = build();

    await controller.run();

    expect(quark.created.single.group, isNull);
    expect(quark.created.single.conflict, UploadConflictChoice.keepBoth);
  });

  test('a file the Quark already holds under its name is not sent', () async {
    phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
    const there = 'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.HEIC';
    quark.landed[there] = 'sha-a';
    final controller = build();

    await controller.run();

    expect(quark.chunkStarts, isEmpty);
    expect(ledger.entry('a', PhoneBackupFile.mainPart)?.path, there);
    expect(controller.status.backedUp, 1);
  });

  test('an original still in iCloud after a run is counted', () async {
    phone.add('a');
    phone.add('b');
    phone.inICloud.add('b');
    final controller = build();

    await controller.run();

    expect(quark.landed.values, ['sha-a']);
    expect(controller.status.waitingOnICloud, 1);
    expect(controller.status.failed, 0);
    expect(controller.status.backedUp, 1);
  });

  group('originals only in iCloud (#5570)', () {
    setUp(() => phone.iCloud = _ICloud.gives);

    test(
      'are downloaded, sent and deleted after what is on the phone',
      () async {
        phone.add('cloud', name: 'IMG_1.HEIC', created: DateTime(2026, 12, 1));
        phone.add('local', name: 'IMG_2.HEIC');
        phone.inICloud.add('cloud');
        final controller = build();
        final lines = <String?>[];
        controller.addListener(
          () => lines.add(PhoneBackupText.statusLine(controller.status)),
        );

        await controller.run();

        expect(quark.landed.values, ['sha-local', 'sha-cloud']);
        expect(phone.downloads, [
          'cloud',
        ], reason: 'one download to hash and send');
        expect(phone.temporaryCopies, 0);
        expect(phone.madeCopies, 1);
        expect(lines, contains('Getting 1 photo from iCloud'));
        expect(controller.status.phase, PhoneBackupPhase.finished);
        expect(controller.status.gettingFromICloud, 0);
        expect(controller.status.waitingOnICloud, 0);
        expect(controller.status.backedUp, 2);
        expect(controller.pending, isEmpty);
        expect(ledger.lastRun!.waitingOnICloud, 0);
      },
    );

    test('go a few at a time until none is waiting', () async {
      for (var i = 0; i < 12; i++) {
        phone.add('c$i');
        phone.inICloud.add('c$i');
      }
      quark.chunkDelay = const Duration(milliseconds: 1);
      final controller = build();

      await controller.run();

      expect(controller.status.waitingOnICloud, 0);
      expect(controller.status.backedUp, 12);
      expect(phone.mostCopies, PhoneBackupConfig.maxICloudDownloads);
      expect(phone.temporaryCopies, 0);
    });

    test('the Quark already knows are not sent', () async {
      phone.add('a');
      phone.inICloud.add('a');
      quark.known.add('sha-a');
      final controller = build();

      await controller.run();

      expect(quark.created, isEmpty);
      expect(controller.status.backedUp, 1);
      expect(controller.status.waitingOnICloud, 0);
      expect(phone.temporaryCopies, 0);
    });

    test('send a Live Photo as its still and its video', () async {
      phone.add('a', name: 'IMG_1.HEIC', liveName: 'IMG_1.MOV');
      phone.inICloud.add('a');
      final controller = build();

      await controller.run();

      expect(quark.landed.values, ['sha-a', 'sha-a-live']);
      expect(controller.pending, isEmpty);
      expect(phone.temporaryCopies, 0);
    });

    test('that fail are listed with their reason and can be retried', () async {
      phone.add('a');
      phone.inICloud.add('a');
      phone.iCloud = _ICloud.fails;
      final controller = build();

      await controller.run();

      expect(
        controller.failures.single.reason,
        PhoneBackupFailureReason.notDownloaded,
      );
      expect(controller.pending!.single.state, PhoneBackupItemState.failed);
      expect(controller.status.failed, 1);
      expect(controller.status.waitingOnICloud, 0);
      expect(phone.temporaryCopies, 0);

      phone.iCloud = _ICloud.gives;
      await controller.retry(['a']);

      expect(controller.failures, isEmpty);
      expect(controller.status.backedUp, 1);
      expect(controller.status.waitingOnICloud, 0);
      expect(quark.landed.values, ['sha-a']);
    });

    test(
      'stop after a few failures and go behind the rest next time',
      () async {
        for (var i = 0; i < 9; i++) {
          phone.add('c$i', created: DateTime(2026, 1, i + 1));
          phone.inICloud.add('c$i');
        }
        phone.iCloud = _ICloud.fails;
        final controller = build();

        await controller.run();

        final tried = phone.downloads.toSet();
        expect(
          tried.length,
          inInclusiveRange(
            PhoneBackupConfig.maxConsecutiveDownloadFailures,
            PhoneBackupConfig.maxConsecutiveDownloadFailures +
                PhoneBackupConfig.maxICloudDownloads -
                1,
          ),
        );
        expect(controller.status.waitingOnICloud, 9 - tried.length);

        phone.downloads.clear();
        phone.iCloud = _ICloud.gives;
        await controller.run();

        expect(phone.downloads.skip(9 - tried.length).toSet(), tried);
        expect(controller.pending, isEmpty);
      },
    );

    test('are not downloaded on mobile data with Wi-Fi only on', () async {
      phone.add('a');
      phone.inICloud.add('a');
      var checks = 0;
      final controller = build(isOnWifi: () async => checks++ == 0);

      await controller.run();

      expect(phone.downloads, isEmpty);
      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
      expect(controller.status.waitingOnICloud, 1);
      expect(controller.failures, isEmpty);
    });

    test('are downloaded on mobile data with Wi-Fi only off', () async {
      settings = settings.copyWith(wifiOnly: false);
      phone.add('a');
      phone.inICloud.add('a');
      phone.onWifi = false;
      final controller = build();

      await controller.run();

      expect(controller.status.backedUp, 1);
    });

    test('leaving Wi-Fi cancels the download', () async {
      phone.add('a');
      phone.inICloud.add('a');
      phone.iCloud = _ICloud.hangs;
      phone.onDownload = () => phone.onWifi = false;
      final controller = build();

      await controller.run();

      expect(phone.canceledDownloads, 1);
      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
      expect(controller.status.waitingOnICloud, 1);
      expect(controller.failures, isEmpty);
      expect(phone.temporaryCopies, 0);
    });

    test('the phone taking back a long wake cancels the download', () async {
      phone.add('a');
      phone.inICloud.add('a');
      phone.iCloud = _ICloud.hangs;
      final background = _Background();
      phone.onDownload = background.stop;
      final controller = build(background: background)..listenForWakes();

      expect(await background.wake(PhoneBackupWake.processing), isFalse);

      expect(phone.canceledDownloads, 1);
      expect(controller.status.phase, PhoneBackupPhase.interrupted);
      expect(controller.status.waitingOnICloud, 1);
    });

    test('are left alone by a short wake', () async {
      phone.add('a');
      phone.inICloud.add('a');
      final background = _Background();
      final controller = build(background: background)..listenForWakes();

      await background.wake(PhoneBackupWake.refresh);
      expect(phone.downloads, isEmpty);

      await background.wake(PhoneBackupWake.processing);
      expect(phone.downloads, ['a']);
      expect(controller.pending, isEmpty);
    });

    test('stop when the phone is low on space, and it says so', () async {
      for (var i = 0; i < 6; i++) {
        phone.add('c$i');
        phone.inICloud.add('c$i');
      }
      phone.iCloud = _ICloud.noSpace;
      final controller = build();

      await controller.run();

      expect(
        phone.downloads.length,
        lessThanOrEqualTo(PhoneBackupConfig.maxICloudDownloads),
      );
      expect(controller.status.isLowOnSpace, isTrue);
      expect(controller.failures, isEmpty);
      expect(
        PhoneBackupText.statusLine(controller.status, now: now),
        'Backed up just now · 6 waiting on iCloud until this phone has more '
        'space',
      );
      expect(
        PhoneBackupText.pendingNote(
          access: PhoneBackupAccess.full,
          enabled: true,
          isLowOnSpace: controller.status.isLowOnSpace,
        ),
        PhoneBackupText.lowOnSpace,
      );

      phone.iCloud = _ICloud.gives;
      await controller.run();

      expect(controller.status.isLowOnSpace, isFalse);
      expect(controller.status.waitingOnICloud, 0);
    });

    test('are deleted from the phone when the upload fails', () async {
      phone.add('a');
      phone.inICloud.add('a');
      quark.mismatches = 2;
      final controller = build();

      await controller.run();

      expect(
        controller.failures.single.reason,
        PhoneBackupFailureReason.mismatch,
      );
      expect(phone.madeCopies, 1);
      expect(phone.temporaryCopies, 0);
    });

    test('are waiting again when the Quark goes out of reach', () async {
      phone.add('a');
      phone.inICloud.add('a');
      quark.dropChunksFrom = 0;
      final controller = build();

      await controller.run();

      expect(controller.status.phase, PhoneBackupPhase.interrupted);
      expect(controller.status.waitingOnICloud, 1);
      expect(
        controller.pending!.single.state,
        PhoneBackupItemState.waitingOnICloud,
      );
      expect(phone.temporaryCopies, 0);
    });

    test('give way to a photo taken while they download', () async {
      for (var i = 0; i < 6; i++) {
        phone.add('c$i');
        phone.inICloud.add('c$i');
      }
      final controller = build();
      phone.onDownload = () {
        phone.onDownload = null;
        phone.add('new');
        unawaited(controller.run());
      };

      await controller.run();

      final order = quark.landed.values.toList();
      expect(
        order.indexOf('sha-new'),
        lessThanOrEqualTo(PhoneBackupConfig.maxICloudDownloads),
      );
      expect(controller.status.backedUp, 7);
      expect(controller.status.waitingOnICloud, 0);
    });
  });

  test('two copies of one photo are sent once', () async {
    phone.add('a', sha: 'same');
    phone.add('b', sha: 'same');
    final controller = build();

    await controller.run();

    expect(quark.landed.values.where((sha) => sha == 'same'), hasLength(1));
    expect(ledger.entry('b', PhoneBackupFile.mainPart), isNotNull);
    expect(controller.status.backedUp, 2);
  });

  test('asks about hashes 1000 at a time and uploads two at a time', () async {
    for (var i = 0; i < 1500; i++) {
      phone.add('asset-$i');
    }
    quark.knowEverythingBut = {'sha-asset-3', 'sha-asset-4', 'sha-asset-5'};
    quark.chunkDelay = const Duration(milliseconds: 1);
    final controller = build();

    await controller.run();

    expect(quark.asked.map((hashes) => hashes.length), [1000, 500]);
    expect(quark.landed, hasLength(3));
    expect(quark.mostAtOnce, 2);
    expect(controller.status.backedUp, 1500);
  });

  test('a drive that is not connected holds the run', () async {
    phone.add('a');
    settings = settings.copyWith(serial: 'USB1');
    final controller = build();

    await controller.run();

    expect(quark.created, isEmpty);
    expect(controller.status.phase, PhoneBackupPhase.needsDevice);

    quark.devices = [_device(serial: 'USB1', name: 'Backup drive')];
    await controller.run();

    expect(quark.created.single.serial, 'USB1');
    expect(controller.deviceName, 'Backup drive');
  });

  test('does nothing while backup is off', () async {
    phone.add('a');
    settings = const PhoneBackupSettings();
    final controller = build();

    await controller.run();

    expect(phone.listed, 0);
    expect(controller.status.phase, PhoneBackupPhase.idle);
  });

  group('turning it on', () {
    setUp(() => settings = const PhoneBackupSettings());

    test('asks for access, picks a device, names the phone, runs', () async {
      phone.add('a');
      phone.model = 'Pixel/8 ';
      final controller = build();

      await controller.setEnabled(true, pick: (_, initial, _) async => initial);
      await pumpEventQueue();

      expect(phone.accessRequests, 1);
      expect(settings.enabled, isTrue);
      expect(settings.serial, _target.serial);
      expect(settings.phoneName, 'Pixel 8');
      expect(settings.wifiOnly, isTrue);
      expect(quark.landed, hasLength(1));
    });

    group('the mobile data question (#5565)', () {
      late int asked;
      setUp(() {
        asked = 0;
        phone.add('a');
        phone.onWifi = false;
      });

      Future<void> turnOn(PhoneBackupController controller, bool? answer) =>
          controller.setEnabled(
            true,
            pick: (_, initial, _) async => initial,
            askMobileData: () async {
              asked++;
              return answer;
            },
          );

      test('uploads nothing until it is answered', () async {
        phone.onWifi = true;
        final answer = Completer<bool?>();
        final controller = build();

        final turningOn = controller.setEnabled(
          true,
          pick: (_, initial, _) async => initial,
          askMobileData: () => answer.future,
        );
        await pumpEventQueue();
        await controller.run();

        expect(settings.enabled, isFalse);
        expect(quark.created, isEmpty);

        answer.complete(false);
        await turningOn;
        await pumpEventQueue();
        expect(settings.enabled, isTrue);
        expect(quark.landed, hasLength(1));
      });

      test('a yes turns Wi-Fi only off and backs up on mobile data', () async {
        final controller = build();

        await turnOn(controller, true);
        await pumpEventQueue();

        expect(settings.wifiOnly, isFalse);
        expect(settings.mobileDataAsked, isTrue);
        expect(quark.landed, hasLength(1));
      });

      test('anything else keeps Wi-Fi only on', () async {
        final controller = build();

        await turnOn(controller, false);
        await pumpEventQueue();

        expect(settings.enabled, isTrue);
        expect(settings.wifiOnly, isTrue);
        expect(settings.mobileDataAsked, isTrue);
        expect(quark.created, isEmpty);
        expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
      });

      test('comes once, across off and on and a restart', () async {
        final first = build();
        await turnOn(first, true);
        await first.setEnabled(false, pick: (_, _, _) async => null);
        await turnOn(first, false);
        expect(asked, 1);

        await first.setEnabled(false, pick: (_, _, _) async => null);
        settings = PhoneBackupSettings.fromJson(settings.toJson());
        final restarted = build();
        await restarted.load();
        await turnOn(restarted, false);

        expect(asked, 1);
        expect(settings.wifiOnly, isFalse);
      });

      test('comes next time when it could not be shown', () async {
        final controller = build();

        await turnOn(controller, null);
        expect(settings.enabled, isTrue);
        expect(settings.wifiOnly, isTrue);
        expect(settings.mobileDataAsked, isFalse);

        await turnOn(controller, true);
        expect(asked, 2);
        expect(settings.wifiOnly, isFalse);
      });

      test('a second tap while it is open does not ask again', () async {
        final answer = Completer<bool?>();
        final controller = build();
        Future<void> tap() => controller.setEnabled(
          true,
          pick: (_, initial, _) async => initial,
          askMobileData: () {
            asked++;
            return answer.future;
          },
        );

        final taps = [tap(), tap()];
        await pumpEventQueue();
        answer.complete(true);
        await Future.wait(taps);

        expect(asked, 1);
        expect(settings.wifiOnly, isFalse);
      });

      test('is not asked when the phone refuses access', () async {
        phone.access = PhoneBackupAccess.denied;

        await turnOn(build(), true);

        expect(asked, 0);
      });

      test('a yes is dropped when another account signed in', () async {
        PhoneBackupAccount account = (key: 'quark-ada', home: '/users/ada');
        final controller = build(account: () => account);

        await controller.setEnabled(
          true,
          pick: (_, initial, _) async => initial,
          askMobileData: () async {
            account = (key: 'quark-bob', home: '/users/bob');
            return true;
          },
        );

        expect(settings.enabled, isFalse);
        expect(settings.wifiOnly, isTrue);
      });

      test('settings stored before it was kept count as asked while backup is '
          'on or Wi-Fi only is off', () {
        bool askedFor(Map<String, dynamic> json) =>
            PhoneBackupSettings.fromJson(json).mobileDataAsked;

        expect(askedFor({'enabled': true, 'wifiOnly': true}), isTrue);
        expect(askedFor({'enabled': false, 'wifiOnly': false}), isTrue);
        expect(askedFor({'enabled': false, 'wifiOnly': true}), isFalse);
        expect(askedFor({}), isFalse);
      });
    });

    test('stays off when the phone refuses access', () async {
      phone.access = PhoneBackupAccess.denied;
      final controller = build();

      await controller.setEnabled(true, pick: (_, initial, _) async => initial);

      expect(settings.enabled, isFalse);
      expect(controller.photoAccess, PhoneBackupAccess.denied);
    });

    test('stays off when the device picker is dismissed', () async {
      final controller = build();

      await controller.setEnabled(true, pick: (_, _, _) async => null);

      expect(settings.enabled, isFalse);
    });

    test('limited access backs up what the phone allows', () async {
      phone.add('a');
      phone.access = PhoneBackupAccess.limited;
      final controller = build();

      await controller.setEnabled(true, pick: (_, initial, _) async => initial);
      await pumpEventQueue();
      await controller.changeAllowedPhotos();

      expect(controller.photoAccess, PhoneBackupAccess.limited);
      expect(phone.pickerOpened, 1);
      expect(quark.landed, hasLength(1));
    });

    // #5140: a home is on built-in storage alone, and only an admin may
    // write anywhere else.
    test('an account that is not an admin is not asked for a device, and '
        'backs up to built-in storage', () async {
      phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
      final controller = build(isAdmin: false);

      await controller.setEnabled(true, pick: (_, _, _) async => fail('asked'));
      await pumpEventQueue();

      expect(settings.enabled, isTrue);
      expect(settings.serial, '');
      expect(quark.landed.keys, [
        'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.HEIC',
      ]);
    });

    test('choosing a device as an account that is not an admin moves a '
        'backup off a drive back to built-in storage', () async {
      settings = const PhoneBackupSettings(
        enabled: true,
        serial: 'USB1',
        phoneName: 'Pixel 8',
      );
      final controller = build(isAdmin: false);
      await controller.load();

      await controller.chooseDevice(pick: (_, _, _) async => fail('asked'));

      expect(settings.serial, '');
    });
  });

  group('in the background (#4164)', () {
    late _Background background;

    setUp(() => background = _Background());

    PhoneBackupController listening() {
      final controller = build(background: background)..listenForWakes();
      expect(background.listening, isTrue);
      return controller;
    }

    test('a wake tells an unreadable sign-in from a signed-out one', () async {
      phone.add('a');
      build(
        background: background,
        account: () => null,
        signInUnreadable: true,
      ).listenForWakes();
      expect(await background.wake(PhoneBackupWake.processing), isFalse);

      final signedOut = _Background();
      build(background: signedOut, account: () => null).listenForWakes();
      expect(await signedOut.wake(PhoneBackupWake.processing), isTrue);
      expect(quark.landed, isEmpty);
    });

    test('a wake runs the same backup as the foreground', () async {
      phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
      phone.add('b');
      final controller = listening();

      expect(await background.wake(PhoneBackupWake.processing), isTrue);

      expect(quark.landed, {
        'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.HEIC': 'sha-a',
        'users/ada/Phone backup/Pixel 8/2024/01/b.jpg': 'sha-b',
      });
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.sha256, 'sha-a');
      expect(controller.status.phase, PhoneBackupPhase.finished);
    });

    test('a wake is answered only after its reminder has moved '
        '(#5572)', () async {
      phone.add('a');
      final moving = Completer<void>();
      DateTime? finishedAt;
      final controller = build(background: background);
      controller.listenForWakes(
        afterWake: () {
          finishedAt = controller.lastFinishedAt;
          return moving.future;
        },
      );

      var answered = false;
      final wake = background
          .wake(PhoneBackupWake.processing)
          .whenComplete(() => answered = true);
      await pumpEventQueue();
      expect(finishedAt, now);
      expect(answered, isFalse);

      moving.complete();
      expect(await wake, isTrue);
    });

    test('a long wake reports its progress for Android (#4165)', () async {
      for (var i = 0; i < 12; i++) {
        phone.add('a$i');
      }
      listening();

      await background.wake(PhoneBackupWake.processing);

      expect(quark.landed, hasLength(12));
      expect(background.reports.first, (
        title: 'Phone backup',
        text: 'Backing up 0 of 12 to your Quark',
        foreground: true,
      ));
      expect(background.reports.last, (
        title: 'Phone backup',
        text: 'Backing up 12 of 12 to your Quark',
        foreground: false,
      ));
    });

    test('a short wake asks for no foreground service', () async {
      phone.add('a');
      listening();

      await background.wake(PhoneBackupWake.processing);

      expect(quark.landed, hasLength(1));
      expect(background.reports, isNotEmpty);
      expect(
        background.reports.map((r) => r.foreground),
        everyElement(isFalse),
      );
    });

    test('a run in the foreground reports nothing', () async {
      phone.add('a');
      final controller = listening();

      await controller.run();

      expect(quark.landed, hasLength(1));
      expect(background.reports, isEmpty);
    });

    test(
      'a large file is sent by the app where there is no uploader',
      () async {
        // Android keeps a long run alive as a foreground service instead.
        background.canHandOff = false;
        phone.add('v', name: 'VID_0001.MOV', size: _bigFile);
        listening();

        await background.wake(PhoneBackupWake.processing);

        expect(background.handedOff, isEmpty);
        expect(quark.landed.values, ['sha-v']);
        expect(ledger.entry('v', PhoneBackupFile.mainPart), isNotNull);
      },
    );

    test('a wake respects Wi-Fi only', () async {
      phone.add('a');
      phone.onWifi = false;
      final controller = listening();

      await background.wake(PhoneBackupWake.processing);

      expect(phone.listed, 0);
      expect(quark.created, isEmpty);
      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
    });

    test('a wake on battery does nothing with Only while charging', () async {
      phone.add('a');
      phone.charging = false;
      settings = settings.copyWith(chargingOnly: true);
      listening();

      expect(await background.wake(PhoneBackupWake.refresh), isTrue);
      expect(phone.listed, 0);

      phone.charging = true;
      await background.wake(PhoneBackupWake.refresh);
      expect(quark.landed.values, ['sha-a']);
    });

    test('a wake on battery runs with Only while charging off', () async {
      phone.add('a');
      phone.charging = false;
      listening();

      await background.wake(PhoneBackupWake.processing);

      expect(quark.landed.values, ['sha-a']);
    });

    test('a wake does nothing while backup is off', () async {
      phone.add('a');
      settings = settings.copyWith(enabled: false);
      listening();

      expect(await background.wake(PhoneBackupWake.processing), isTrue);
      expect(phone.listed, 0);
    });

    test('a wake during a run joins it rather than starting another', () async {
      for (final id in ['a', 'b', 'c']) {
        phone.add(id);
      }
      quark.chunkDelay = const Duration(milliseconds: 1);
      final controller = listening();

      final foreground = controller.run();
      final woken = background.wake(PhoneBackupWake.processing);
      final again = background.wake(PhoneBackupWake.refresh);
      expect(controller.isRunning, isTrue);
      await Future.wait([foreground, woken, again]);

      expect(phone.listed, 1);
      expect(quark.created, hasLength(3));
      expect(quark.landed, hasLength(3));
    });

    test('a refresh backs up only the newest few', () async {
      for (var day = 1; day <= 8; day++) {
        phone.add('p$day', created: DateTime(2026, 11, day));
      }
      listening();

      await background.wake(PhoneBackupWake.refresh);

      expect(quark.landed.values.toSet(), {
        for (
          var day = 8;
          day > 8 - PhoneBackupConfig.refreshWakeMaxFiles;
          day--
        )
          'sha-p$day',
      });
    });

    test('the phone taking the time back stops the run', () async {
      for (final id in ['a', 'b', 'c']) {
        phone.add(id);
      }
      final controller = listening();
      quark.onLanded = background.stop;

      expect(await background.wake(PhoneBackupWake.processing), isFalse);

      expect(quark.landed.length, lessThan(3));
      expect(controller.status.phase, PhoneBackupPhase.interrupted);

      // The next run is not held back by the last wake's stop.
      await controller.run();
      expect(quark.landed, hasLength(3));
    });

    group('looks for the Quark first (#5566)', () {
      late List<String> events;

      /// A controller whose connection writes to [events]; [connect] says
      /// what connecting does.
      PhoneBackupController connecting({
        Future<void> Function()? connect,
        Future<List<PhoneBackupAsset>> Function()? listAssets,
      }) {
        quark.onLanded = () => events.add('landed');
        return build(
          background: background,
          listAssets: listAssets,
          connectForWake: () {
            events.add('connect');
            return connect?.call() ?? Future.value();
          },
          disconnectAfterWake: () async => events.add('disconnect'),
        )..listenForWakes();
      }

      setUp(() => events = []);

      test('and disconnects once the run is over', () async {
        phone.add('a');
        connecting();

        expect(await background.wake(PhoneBackupWake.processing), isTrue);

        expect(events, ['connect', 'landed', 'disconnect']);
      });

      test('disconnects after a run that failed', () async {
        phone.add('a');
        connecting(listAssets: () async => throw StateError('no library'));

        await background.wake(PhoneBackupWake.processing);

        expect(events, ['connect', 'disconnect']);
      });

      test('still runs when connecting fails', () async {
        phone.add('a');
        connecting(connect: () async => throw StateError('no route'));

        expect(await background.wake(PhoneBackupWake.processing), isTrue);

        expect(events, ['connect', 'landed', 'disconnect']);
      });

      test('but not in a short wake', () async {
        phone.add('a');
        connecting();

        await background.wake(PhoneBackupWake.refresh);

        expect(events, isNot(contains('connect')));
        expect(quark.landed, hasLength(1));
      });

      test('but not off Wi-Fi with Wi-Fi only on', () async {
        phone.add('a');
        phone.onWifi = false;
        connecting();

        await background.wake(PhoneBackupWake.processing);
        expect(events, isNot(contains('connect')));

        settings = settings.copyWith(wifiOnly: false);
        await background.wake(PhoneBackupWake.processing);
        expect(events, containsAllInOrder(['connect', 'landed']));
      });

      test('but not for a wake that does nothing', () async {
        settings = settings.copyWith(enabled: false);
        connecting();

        await background.wake(PhoneBackupWake.processing);

        expect(events, isEmpty);
      });

      test('once for two wakes, and disconnects after both', () async {
        phone.add('a');
        connecting();

        await Future.wait([
          background.wake(PhoneBackupWake.processing),
          background.wake(PhoneBackupWake.processing),
        ]);

        expect(events, ['connect', 'landed', 'disconnect']);
      });

      test('a stop while connecting ends it with nothing sent', () async {
        phone.add('a');
        final never = Completer<void>();
        connecting(connect: () => never.future);

        final wake = background.wake(PhoneBackupWake.processing);
        await pumpEventQueue();
        expect(events, ['connect']);
        background.stop();
        expect(events, ['connect', 'disconnect']);

        expect(await wake, isFalse);
        expect(phone.listed, 0);
        expect(quark.landed, isEmpty);
      });

      test('a stop during the run disconnects at once', () async {
        for (final id in ['a', 'b', 'c']) {
          phone.add(id);
        }
        connecting();
        quark.onLanded = () {
          background.stop();
          events.add('stopped');
        };

        expect(await background.wake(PhoneBackupWake.processing), isFalse);

        expect(events.take(3), ['connect', 'disconnect', 'stopped']);
        expect(quark.landed.length, lessThan(3));
      });

      test(
        'in an iPhone\'s long run and not in its short one (#5567)',
        () async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          phone.add('a');
          connecting();

          await background.wake(PhoneBackupWake.refresh);
          expect(events, isNot(contains('connect')));

          events.clear();
          phone.add('b');
          await background.wake(PhoneBackupWake.processing);
          expect(events, ['connect', 'landed', 'disconnect']);
        },
      );

      test('an iPhone taking the time back while it connects is answered '
          'at once (#5567)', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        phone.add('a');
        connecting(connect: () => Completer<void>().future);

        final wake = background.wake(PhoneBackupWake.processing);
        await pumpEventQueue();
        background.stop();
        await pumpEventQueue();

        expect(await wake.timeout(Duration.zero), isFalse);
        expect(events, ['connect', 'disconnect']);
        expect(quark.landed, isEmpty);
      });

      test('a connection slow to close holds up a stop only so long', () async {
        phone.add('a');
        var closes = 0;
        build(
          background: background,
          connectForWake: () => Completer<void>().future,
          disconnectAfterWake: () {
            closes++;
            return Completer<void>().future;
          },
        ).listenForWakes();

        final wake = background.wake(PhoneBackupWake.processing);
        await pumpEventQueue();
        background.stop();

        expect(
          await wake.timeout(
            PhoneBackupConfig.disconnectTimeout + const Duration(seconds: 2),
          ),
          isFalse,
        );
        expect(closes, 1);
      });

      group('through the real connection (#5567)', () {
        const home = 'https://quark.local';
        const remote = 'http://127.0.0.1:41000';
        late Set<String> answering;
        late StoredPause? pause;
        late int closed;
        Completer<String?>? proxy;

        setUp(() {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          answering = {};
          pause = null;
          closed = 0;
          proxy = null;
          phone.add('a');
        });

        /// The address a long run used, or null for the home address.
        Future<({bool finished, String? url, bool landed})> longRun({
          Future<void> Function()? during,
        }) async {
          final connection = ConnectionController(
            probe: (address) async => answering.contains(address),
            activeHost: () => HostEntry(
              name: 'Home',
              hostAddress: home,
              remoteAddress: 'http://100.64.0.7:80',
            ),
            activeHostChanges: ChangeNotifier(),
            requirePause: (_) async => pause,
            backgroundProxy: (_, {String host = ''}) =>
                proxy?.future ?? Future.value(remote),
            stopBackgroundTunnel: () async => closed++,
          );
          addTearDown(connection.dispose);
          String? url;
          build(
            background: background,
            connectForWake: connection.connectForRun,
            disconnectAfterWake: connection.endRun,
            listAssets: () {
              url = connection.baseUrl;
              return phone.list();
            },
          ).listenForWakes();
          final wake = background.wake(PhoneBackupWake.processing);
          await during?.call();
          final finished = await wake;
          return (
            finished: finished,
            url: url,
            landed: quark.landed.isNotEmpty,
          );
        }

        test('home', () async {
          answering = {home, remote};
          expect(await longRun(), (finished: true, url: null, landed: true));
          expect(closed, 0);
        });

        test('remote', () async {
          answering = {remote};
          expect(await longRun(), (finished: true, url: remote, landed: true));
          expect(closed, 1);
        });

        test('paused', () async {
          answering = {remote};
          pause = const StoredPause(choice: DevicePauseChoice.untilManual);
          expect((await longRun()).url, isNull);
          expect(closed, 0);
        });

        test('out of reach', () async {
          expect((await longRun()).url, isNull);
          expect(closed, 1);
        });

        test('a stop while connecting', () async {
          answering = {remote};
          final connecting = proxy = Completer<String?>();
          final result = await longRun(
            during: () async {
              await pumpEventQueue();
              background.stop();
            },
          );
          connecting.complete(remote);
          await pumpEventQueue();

          expect(result, (finished: false, url: null, landed: false));
          expect(closed, 1);
        });
      });

      test('a request that hangs does not hold up a stop', () async {
        phone.add('a');
        final hung = Completer<List<PhoneBackupAsset>>();
        final controller = build(
          background: background,
          listAssets: () => hung.future,
          disconnectAfterWake: () async => events.add('disconnect'),
          autoDispose: false,
        )..listenForWakes();

        final wake = background.wake(PhoneBackupWake.processing);
        await pumpEventQueue();
        expect(controller.isRunning, isTrue);
        background.stop();

        expect(await wake.timeout(const Duration(seconds: 6)), isFalse);
        hung.complete([]);
        await pumpEventQueue();
        controller.dispose();
      });
    });

    test('turning backup on and off schedules the wakes', () async {
      settings = const PhoneBackupSettings();
      final controller = listening();
      await controller.load();
      expect(background.schedules.last, (
        enabled: false,
        chargingOnly: false,
        wifiOnly: true,
      ));

      await controller.setEnabled(
        true,
        pick: (targets, initial, notice) async => _target,
      );
      // The run turning it on starts reads the settings as they were.
      await controller.run();
      await controller.setChargingOnly(true);

      expect(settings.chargingOnly, isTrue);
      expect(background.schedules.last, (
        enabled: true,
        chargingOnly: true,
        wifiOnly: true,
      ));
      expect(phone.notificationRequests, 1);

      await controller.setEnabled(false, pick: (_, _, _) async => null);
      expect(background.schedules.last, (
        enabled: false,
        chargingOnly: true,
        wifiOnly: true,
      ));

      await controller.setWifiOnly(false);
      expect(background.schedules.last.wifiOnly, isFalse);
    });

    test('a large file goes to the background uploader', () async {
      phone.add('v', name: 'VID_0001.MOV', size: _bigFile);
      phone.add('a');
      listening();

      await background.wake(PhoneBackupWake.processing);

      expect(background.handedOff, hasLength(1));
      final handOff = background.handedOff.single;
      expect(handOff.path, '/container/VID_0001.MOV');
      expect(handOff.offset, 0);
      expect(handOff.total, _bigFile);
      expect(handOff.wifiOnly, isTrue);
      expect(handOff.tag['sha256'], 'sha-v');
      expect(quark.created.map((s) => s.sha256), ['sha-v', 'sha-a']);
      expect(quark.landed.values, ['sha-a'], reason: 'the app sends no chunk');
      expect(ledger.entry('v', PhoneBackupFile.mainPart), isNull);
      expect(sessions.read(handOff.id), isNotNull);
    });

    test('a file still uploading is left alone by the next run', () async {
      phone.add('v', size: _bigFile);
      final controller = listening();
      await background.wake(PhoneBackupWake.processing);
      final hashed = phone.hashed;

      await controller.run();

      expect(quark.created, hasLength(1));
      expect(phone.hashed, hashed);
    });

    test('the Quark confirming the checksum records the file', () async {
      final created = DateTime(2026, 11, 25);
      phone.add('v', size: _bigFile, created: created);
      final controller = listening();
      await background.wake(PhoneBackupWake.processing);
      final id = background.handedOff.single.id;
      quark.known.add('sha-v');
      background.finish(
        id,
        200,
        '{"offset":$_bigFile,"complete":true,'
        '"path":"users/ada/Phone backup/Pixel 8/2026/11/v.jpg",'
        '"sha256":"sha-v"}',
      );

      await controller.run();

      final entry = ledger.entry('v', PhoneBackupFile.mainPart)!;
      expect(entry.sha256, 'sha-v');
      expect(entry.size, _bigFile);
      expect(entry.path, 'users/ada/Phone backup/Pixel 8/2026/11/v.jpg');
      expect(entry.created, created);
      expect(controller.newestCapture, created);
      expect(sessions.read(id), isNull);
      expect(quark.created, hasLength(1), reason: 'nothing sent again');
    });

    for (final (what, status, body) in [
      ('another hash', 200, '{"complete":true,"sha256":"sha-other"}'),
      ('no hash', 200, '{"complete":true}'),
      ('a checksum mismatch', 422, '{"error":"mismatch"}'),
      ('no answer', 0, ''),
    ]) {
      test('an answer with $what records nothing', () async {
        phone.add('v', size: _bigFile);
        final controller = listening();
        await background.wake(PhoneBackupWake.processing);
        background.finish(background.handedOff.single.id, status, body);

        await controller.run();

        expect(
          ledger.entry('v', PhoneBackupFile.mainPart),
          isNull,
          reason: 'handed off again rather than recorded',
        );
        expect(background.handedOff, hasLength(2));
      });
    }

    test('a Live Photo is never handed off', () async {
      phone.add('l', liveName: 'IMG_0001.MOV', size: _bigFile);
      listening();

      await background.wake(PhoneBackupWake.processing);

      expect(background.handedOff, isEmpty);
      expect(quark.landed, hasLength(2));
    });

    test('a file the uploader refuses is sent by the app', () async {
      phone.add('v', size: _bigFile);
      background.accept = false;
      listening();

      await background.wake(PhoneBackupWake.processing);

      expect(quark.landed.values, ['sha-v']);
      expect(ledger.entry('v', PhoneBackupFile.mainPart), isNotNull);
    });
  });

  group('ordinary photos with Quark open (#5568)', () {
    late _Background background;

    setUp(() => background = _Background());

    /// Quark as it opens, over whatever the uploader still holds.
    PhoneBackupController open() =>
        build(background: background, openHandOffMinBytes: 10)
          ..listenForWakes();

    void addPhotos(int count) {
      for (var i = 0; i < count; i++) {
        phone.add('p$i');
      }
    }

    test('go to the uploader and count once the Quark confirmed '
        'them', () async {
      addPhotos(3);
      background.onHandOff = (id) => background.land(id, quark);
      final controller = open();

      await controller.run();

      expect(background.handedOff, hasLength(3));
      expect(
        background.handedOff.map((h) => h.minFreeBytes),
        everyElement(PhoneBackupConfig.handOffMinFreeBytes),
      );
      expect(quark.landed, isEmpty, reason: 'the app sent nothing itself');
      for (var i = 0; i < 3; i++) {
        expect(
          ledger.entry('p$i', PhoneBackupFile.mainPart)!.sha256,
          'sha-p$i',
        );
      }
      expect(controller.status.backedUp, 3);
      expect(controller.status.phase, PhoneBackupPhase.finished);
    });

    test('are not recorded while they are still on their way', () async {
      addPhotos(2);
      final controller = open();

      await controller.run();

      expect(background.handedOff, hasLength(2));
      expect(ledger.entry('p0', PhoneBackupFile.mainPart), isNull);
      expect(controller.status.backedUp, 0);
    });

    test('are not sent again when Quark opens during the uploads', () async {
      addPhotos(3);
      await open().run();
      expect(quark.created, hasLength(3));

      // One lands between the two, one after the second has asked.
      background.land(background.handedOff[0].id, quark);
      final again = open();
      await again.run();
      background.land(background.handedOff[1].id, quark);
      await again.run();

      expect(quark.created, hasLength(3));
      expect(background.handedOff, hasLength(3));
      expect(quark.landed, isEmpty);
      expect(ledger.entry('p0', PhoneBackupFile.mainPart), isNotNull);
      expect(ledger.entry('p1', PhoneBackupFile.mainPart), isNotNull);
      expect(ledger.entry('p2', PhoneBackupFile.mainPart), isNull);
    });

    test('are sent by the app itself in a background wake', () async {
      addPhotos(2);
      open();

      await background.wake(PhoneBackupWake.processing);

      expect(background.handedOff, isEmpty);
      expect(quark.landed, hasLength(2));
    });

    test('too small to matter are sent by the app', () async {
      phone.add('tiny', size: 9);
      await open().run();

      expect(background.handedOff, isEmpty);
      expect(quark.landed.values, ['sha-tiny']);
    });

    test('are sent by the app once the uploader is full', () async {
      addPhotos(PhoneBackupConfig.maxHandOffs + 3);

      await open().run();

      expect(background.handedOff, hasLength(PhoneBackupConfig.maxHandOffs));
      expect(quark.landed, hasLength(3));
    });

    test('from an earlier run keep their places', () async {
      addPhotos(PhoneBackupConfig.maxHandOffs);
      await open().run();
      phone.add('new');

      await open().run();

      expect(background.handedOff, hasLength(PhoneBackupConfig.maxHandOffs));
      expect(quark.landed.values, ['sha-new']);
    });

    test('take the places others leave', () async {
      addPhotos(40);
      quark.chunkDelay = const Duration(milliseconds: 5);
      quark.onLanded = () {
        for (final h in background.handedOff.toList()) {
          if (!quark.known.contains(h.tag['sha256'])) {
            background.land(h.id, quark);
          }
        }
      };

      await open().run();

      expect(
        background.handedOff.length,
        greaterThan(PhoneBackupConfig.maxHandOffs),
      );
      expect(background.mostAtOnce, PhoneBackupConfig.maxHandOffs);
      expect(quark.created, hasLength(40));
    });

    test('leave only a few places to large files', () async {
      for (var i = 0; i < 6; i++) {
        phone.add('v$i', size: _bigFile);
      }
      addPhotos(1);

      await open().run();

      expect(
        background.handedOff.where((h) => h.total == _bigFile),
        hasLength(PhoneBackupConfig.maxLargeHandOffs),
      );
      expect(background.handedOff.last.total, 10);
      expect(quark.landed, hasLength(2));
    });

    test('of a Live Photo stay with the app', () async {
      phone.add('l', liveName: 'IMG_0001.MOV');
      await open().run();

      expect(background.handedOff, isEmpty);
      expect(quark.landed, hasLength(2));
    });

    test('that are the same picture twice are sent once', () async {
      phone.add('a', sha: 'same');
      phone.add('b', sha: 'same');
      background.onHandOff = (id) => background.land(id, quark);
      final controller = open();

      await controller.run();

      expect(quark.created, hasLength(1));
      expect(ledger.entry('a', PhoneBackupFile.mainPart), isNotNull);
      expect(ledger.entry('b', PhoneBackupFile.mainPart), isNotNull);
      expect(controller.status.backedUp, 2);
    });

    test('that are a copy of one still uploading wait for it', () async {
      phone.add('a', sha: 'same');
      await open().run();
      phone.add('b', sha: 'same');

      await open().run();
      expect(quark.created, hasLength(1));

      background.land(background.handedOff.single.id, quark);
      await open().run();
      expect(quark.created, hasLength(1));
      expect(ledger.entry('b', PhoneBackupFile.mainPart), isNotNull);
    });

    test('that got no answer are sent by the next run', () async {
      phone.add('a');
      background.onHandOff = (id) => background.finish(id, 0, '');
      final controller = open();
      await controller.run();
      expect(ledger.entry('a', PhoneBackupFile.mainPart), isNull);

      background.onHandOff = (id) => background.land(id, quark);
      await controller.run();

      expect(background.handedOff, hasLength(2));
      expect(quark.created, hasLength(1), reason: 'the session is resumed');
      expect(ledger.entry('a', PhoneBackupFile.mainPart), isNotNull);
    });

    test('do not hold up a photo taken while they upload', () async {
      phone.add('a');
      final controller = open();
      background.onHandOff = (id) {
        if (!id.startsWith('a|')) return background.land(id, quark);
        phone.add('b');
        // Once the run has nothing left but to wait.
        Timer(const Duration(milliseconds: 3), () => controller.run());
      };

      await controller.run();

      expect(ledger.entry('b', PhoneBackupFile.mainPart), isNotNull);
      expect(background.handedOff, hasLength(2));
    });
  });

  group('the Phone backup screen (#4166)', () {
    PhoneBackupLedgerEntry held(String id, DateTime created) =>
        PhoneBackupLedgerEntry(
          assetId: id,
          part: PhoneBackupFile.mainPart,
          modified: DateTime(2024, 1, 1),
          size: 10,
          sha256: 'sha-$id',
          path: '',
          created: created,
        );

    test('counts and the newest date come from the ledger', () async {
      await ledger.record(held('a', DateTime(2025, 6, 1)));
      await ledger.record(held('b', DateTime(2026, 11, 20)));
      await ledger.record(held('c', DateTime(2024, 2, 2)));
      await ledger.recordRun(
        PhoneBackupRun(
          at: DateTime(2026, 12, 1, 18),
          finished: true,
          total: 5,
          backedUp: 3,
          waitingOnICloud: 1,
        ),
      );
      final controller = build();
      expect(controller.isLoaded, isFalse);

      await controller.load();

      expect(controller.isLoaded, isTrue);
      expect(phone.listed, 0, reason: 'nothing ran');
      expect(controller.status.total, 5);
      expect(controller.status.backedUp, 3);
      expect(controller.status.waitingOnICloud, 1);
      expect(controller.status.phase, PhoneBackupPhase.idle);
      expect(controller.newestCapture, DateTime(2026, 11, 20));
      expect(controller.lastFinishedAt, DateTime(2026, 12, 1, 18));
    });

    test('a run records capture dates and when it finished', () async {
      phone.add('a', created: DateTime(2024, 3, 9));
      phone.add('b', created: DateTime(2025, 11, 30));
      phone.inICloud.add('c');
      phone.add('c', created: DateTime(2026, 1, 1));
      final controller = build();

      await controller.run();

      expect(controller.newestCapture, DateTime(2025, 11, 30));
      expect(controller.lastFinishedAt, now);
      final run = ledger.lastRun!;
      expect(run.finished, isTrue);
      expect(run.total, 3);
      expect(run.backedUp, 2);
      expect(run.waitingOnICloud, 1);
    });

    test('a run that stops short does not count as finished', () async {
      phone.add('a');
      final controller = build();
      quark.onChunk = (start) {
        if (start == 4) phone.onWifi = false;
      };

      await controller.run();

      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
      expect(ledger.lastRun!.finished, isFalse);
      expect(controller.lastFinishedAt, isNull);
    });

    test('a failure is listed with its name and reason', () async {
      phone.add('a', name: 'IMG_0001.HEIC');
      quark.mismatches = 2;
      final controller = build();

      await controller.run();

      expect(controller.failures, hasLength(1));
      final failure = controller.failures.single;
      expect(failure.assetId, 'a');
      expect(failure.name, 'IMG_0001.HEIC');
      expect(failure.reason, PhoneBackupFailureReason.mismatch);
      expect(controller.status.failed, 1);
    });

    test('retry runs just the items it is given', () async {
      phone.add('a');
      phone.add('b');
      quark.mismatches = 4;
      final controller = build();
      await controller.run();
      expect(
        controller.failures.map((f) => f.assetId),
        unorderedEquals(['a', 'b']),
      );
      final finished = ledger.lastRun;
      phone.add('c');
      now = now.add(const Duration(hours: 1));

      await controller.retry(['a']);

      expect(quark.landed.values, ['sha-a']);
      expect(controller.failures.map((f) => f.assetId), ['b']);
      expect(controller.status.failed, 1);
      expect(controller.status.backedUp, 1);
      expect(controller.status.total, 3);
      expect(
        ledger.lastRun,
        same(finished),
        reason: 'a retry is not a run through the library',
      );
    });

    test('retry all runs every failure and nothing else', () async {
      phone.add('a');
      phone.add('b');
      quark.mismatches = 4;
      final controller = build();
      await controller.run();
      phone.add('c');

      await controller.retryAll();

      expect(quark.landed.values, unorderedEquals(['sha-a', 'sha-b']));
      expect(controller.failures, isEmpty);
      expect(controller.status.failed, 0);
    });

    test('a failure for an item no longer on the phone is not shown', () async {
      phone.add('a');
      phone.add('b');
      quark.mismatches = 4;
      final controller = build();
      await controller.run();

      phone.remove('a');
      quark.mismatches = 2;
      await controller.run();

      expect(controller.failures.map((f) => f.assetId), ['b']);
      expect(controller.status.failed, 1);
    });

    test('warns after 7 days without a finished run, and clears', () async {
      await ledger.recordRun(
        PhoneBackupRun(at: DateTime(2026, 11, 25, 10), finished: true),
      );
      final controller = build();
      await controller.load();
      expect(controller.needsCatchUp, isFalse, reason: 'an hour short of 7');

      now = DateTime(2026, 12, 2, 10);
      expect(controller.needsCatchUp, isTrue);

      phone.onWifi = false;
      await controller.run();
      expect(controller.needsCatchUp, isTrue, reason: 'nothing finished');

      phone.onWifi = true;
      await controller.run();
      expect(controller.needsCatchUp, isFalse);
    });

    test('counts the 7 days from turning backup on', () async {
      settings = const PhoneBackupSettings();
      phone.onWifi = false;
      final controller = build();
      await controller.setEnabled(
        true,
        pick: (targets, initial, notice) async => _target,
      );
      await pumpEventQueue();
      expect(settings.enabledAt, now);

      now = now.add(const Duration(days: 8));
      expect(controller.needsCatchUp, isTrue);

      await controller.setEnabled(false, pick: (_, _, _) async => null);
      expect(controller.needsCatchUp, isFalse, reason: 'backup is off');
    });

    test('re-enabling backup resets the 7-day catch-up window', () async {
      await ledger.recordRun(PhoneBackupRun(at: now, finished: true));
      final controller = build();
      await controller.load();

      await controller.setEnabled(false, pick: (_, _, _) async => null);
      now = now.add(const Duration(days: 10));
      phone.onWifi = false;
      await controller.setEnabled(true, pick: (_, initial, _) async => initial);
      await pumpEventQueue();

      expect(
        controller.needsCatchUp,
        isFalse,
        reason: 'the 7-day window restarts from when backup was turned back on',
      );

      now = now.add(const Duration(days: 7));
      expect(controller.needsCatchUp, isTrue);
    });

    test(
      'retry preserves waitingOnICloud and does not report backed up just now',
      () async {
        phone.add('a');
        phone.add('b');
        phone.inICloud.add('b');
        quark.mismatches = 2;
        final controller = build();
        await controller.run();
        final finishedAt = now;
        expect(controller.status.waitingOnICloud, 1);
        expect(controller.status.failed, 1);

        now = now.add(const Duration(hours: 2));
        await controller.retry(['a']);

        expect(controller.status.waitingOnICloud, 1);
        expect(controller.status.failed, 0);
        expect(controller.status.finishedAt, finishedAt);
        expect(controller.status.phase, PhoneBackupPhase.idle);
        expect(PhoneBackupText.statusLine(controller.status, now: now), isNull);
      },
    );

    test(
      'retry that finishes the last remaining item keeps the last full run time',
      () async {
        phone.add('a');
        quark.mismatches = 2;
        final controller = build();
        await controller.run();
        final finishedAt = now;
        expect(controller.status.failed, 1);

        now = now.add(const Duration(hours: 2));
        await controller.retry(['a']);

        expect(controller.status.failed, 0);
        expect(controller.status.backedUp, 1);
        expect(controller.status.total, 1);
        expect(controller.status.finishedAt, finishedAt);
        expect(
          PhoneBackupText.statusLine(controller.status, now: now),
          'Backed up 2 hours ago',
        );
      },
    );

    test(
      'retry before any full run does not report backed up just now',
      () async {
        phone.add('a');
        phone.add('b');
        await ledger.recordFailure(
          PhoneBackupFailure(
            assetId: 'a',
            reason: PhoneBackupFailureReason.refused,
            at: now,
            name: 'a.jpg',
          ),
        );
        final controller = build();
        await controller.load();

        await controller.retry(['a']);

        expect(controller.status.finishedAt, isNull);
        expect(controller.status.phase, PhoneBackupPhase.idle);
        expect(PhoneBackupText.statusLine(controller.status, now: now), isNull);
      },
    );

    test(
      'notifies listeners when isRunning becomes true before listing',
      () async {
        final listing = Completer<List<PhoneBackupAsset>>();
        final states = <bool>[];
        final controller = build(listAssets: () => listing.future);
        controller.addListener(() => states.add(controller.isRunning));

        final run = controller.run();
        await pumpEventQueue();

        expect(controller.isRunning, isTrue);
        expect(states, contains(true));

        listing.complete(const []);
        await run;
        expect(controller.isRunning, isFalse);
        expect(states.last, isFalse);
      },
    );

    test('sign-out clears ledger state and still marks isLoaded', () async {
      await ledger.record(held('a', DateTime(2026, 11, 20)));
      await ledger.recordFailure(
        PhoneBackupFailure(
          assetId: 'b',
          reason: PhoneBackupFailureReason.refused,
          at: now,
          name: 'b.jpg',
        ),
      );
      await ledger.recordRun(
        PhoneBackupRun(
          at: now,
          finished: true,
          total: 5,
          backedUp: 3,
          waitingOnICloud: 1,
        ),
      );
      PhoneBackupAccount? current = (key: 'quark-ada', home: '/users/ada');
      final controller = build(account: () => current);
      await controller.load();
      expect(controller.isLoaded, isTrue);
      expect(controller.status.total, 5);
      expect(controller.failures, hasLength(1));

      current = null;
      await controller.load();

      expect(controller.isLoaded, isTrue);
      expect(controller.lastFinishedAt, isNull);
      expect(controller.newestCapture, isNull);
      expect(controller.failures, isEmpty);
      expect(controller.status.total, 0);
      expect(controller.status.backedUp, 0);
      expect(controller.status.failed, 0);
      expect(controller.status.waitingOnICloud, 0);
    });

    test('account switch during _openFor aborts the stale run', () async {
      final openA = Completer<PhoneBackupLedger>();
      final ledgerA = InMemoryPhoneBackupLedger();
      final ledgerB = InMemoryPhoneBackupLedger();
      await ledgerB.record(held('b', DateTime(2026, 11, 20)));
      await ledgerB.recordRun(
        PhoneBackupRun(at: now, finished: true, total: 9, backedUp: 9),
      );
      PhoneBackupAccount? current = (key: 'quark-ada', home: '/users/ada');
      final controller = build(
        account: () => current,
        openLedger: (key) =>
            key == 'quark-ada' ? openA.future : Future.value(ledgerB),
      );

      final staleRun = controller.run();
      await pumpEventQueue();

      current = (key: 'quark-grace', home: '/users/grace');
      await controller.load();
      openA.complete(ledgerA);
      await staleRun;

      expect(phone.listed, 0, reason: 'stale run must not list or run');
      expect(controller.newestCapture, DateTime(2026, 11, 20));
      expect(controller.status.total, 9);
      expect(controller.status.backedUp, 9);
    });

    test('a run while backup is off keeps the ledger summary counts', () async {
      await ledger.recordRun(
        PhoneBackupRun(
          at: now,
          finished: true,
          total: 10,
          backedUp: 8,
          waitingOnICloud: 1,
        ),
      );
      settings = const PhoneBackupSettings();
      final controller = build();
      await controller.load();

      await controller.run();

      expect(controller.status.phase, PhoneBackupPhase.idle);
      expect(controller.status.total, 10);
      expect(controller.status.backedUp, 8);
      expect(controller.status.waitingOnICloud, 1);
    });
  });

  group('what is not on the Quark yet (#4452)', () {
    PhoneBackupLedgerEntry held(String id, {DateTime? modified}) =>
        PhoneBackupLedgerEntry(
          assetId: id,
          part: PhoneBackupFile.mainPart,
          modified: modified ?? DateTime(2024, 1, 1),
          size: 10,
          sha256: 'sha-$id',
          path: '',
        );

    test('is null until the library has been read', () async {
      phone.add('a');
      final controller = build();

      await controller.load();

      expect(controller.pending, isNull);
    });

    test('is the library less the ledger, newest first', () async {
      phone.add('old', created: DateTime(2023, 5, 1));
      phone.add('held', created: DateTime(2025, 1, 1));
      phone.add('new', created: DateTime(2026, 2, 1));
      phone.add('edited', created: DateTime(2024, 6, 1), modified: now);
      await ledger.record(held('held'));
      await ledger.record(held('edited'));
      quark.known.add('sha-held');
      final controller = build();

      await controller.checkLibrary();

      expect(controller.pending!.map((p) => p.asset.id), [
        'new',
        'edited',
        'old',
      ]);
      expect(
        controller.pending!.map((p) => p.state),
        everyElement(PhoneBackupItemState.waiting),
      );
      expect(quark.created, isEmpty, reason: 'reading the list sends nothing');
    });

    test('is empty once a run has backed everything up', () async {
      phone.add('a');
      final controller = build();

      await controller.run();

      expect(controller.pending, isEmpty);
    });

    test('a failed item carries its reason', () async {
      phone.add('a');
      quark.mismatches = 2;
      final controller = build();

      await controller.run();

      final item = controller.pending!.single;
      expect(item.state, PhoneBackupItemState.failed);
      expect(item.failure!.reason, PhoneBackupFailureReason.mismatch);
    });

    test('an original only in iCloud is waiting on iCloud', () async {
      phone.add('a');
      phone.inICloud.add('a');
      final controller = build();

      await controller.run();

      expect(
        controller.pending!.single.state,
        PhoneBackupItemState.waitingOnICloud,
      );
    });

    test('an item being sent is uploading, the others waiting', () async {
      phone.add('a', created: DateTime(2026, 1, 1));
      final controller = build();
      await controller.checkLibrary();
      final seen = <PhoneBackupItemState>[];
      quark.onChunk = (start) {
        if (start == 0) seen.add(controller.pending!.single.state);
      };

      await controller.run();

      expect(seen, [PhoneBackupItemState.uploading]);
      expect(controller.pending, isEmpty);
    });

    test('an item with the background uploader is uploading', () async {
      phone.add('big', size: _bigFile);
      final controller = build(background: _Background());

      await controller.run();

      expect(controller.pending!.single.state, PhoneBackupItemState.uploading);
    });

    test('Back up now runs for every pending item', () async {
      phone.add('a');
      phone.add('b');
      quark.mismatches = 4;
      final controller = build();
      await controller.run();
      final finished = ledger.lastRun;
      phone.add('c');
      await controller.checkLibrary();
      expect(controller.pending, hasLength(3));

      await controller.backUpPending();

      expect(quark.landed.values, unorderedEquals(['sha-a', 'sha-b', 'sha-c']));
      expect(controller.pending, isEmpty);
      expect(ledger.lastRun, same(finished));
    });

    test('retrying one failed item sends only that one', () async {
      phone.add('a');
      phone.add('b');
      quark.mismatches = 4;
      final controller = build();
      await controller.run();

      await controller.retry(['b']);

      expect(quark.landed.values, ['sha-b']);
      expect(controller.pending!.map((p) => p.asset.id), ['a']);
    });

    test('limited access lists only what the phone lets Quark see', () async {
      phone.add('a');
      phone.access = PhoneBackupAccess.limited;
      final controller = build();

      await controller.checkLibrary();

      expect(controller.photoAccess, PhoneBackupAccess.limited);
      expect(controller.pending!.map((p) => p.asset.id), ['a']);
    });

    test('no access reads nothing and lists nothing', () async {
      phone.add('a');
      phone.access = PhoneBackupAccess.denied;
      final controller = build();

      await controller.checkLibrary();

      expect(controller.photoAccess, PhoneBackupAccess.denied);
      expect(controller.pending, isNull);
      expect(phone.listed, 0);
    });

    test('a library that cannot be read is an error', () async {
      final controller = build(
        listAssets: () async => throw Exception('no library'),
      );

      await controller.checkLibrary();

      expect(controller.libraryError, isA<Exception>());
      expect(controller.pending, isNull);
    });

    test('revoking access clears pending on checkLibrary and run', () async {
      phone.add('a');
      final controller = build();
      await controller.checkLibrary();
      expect(controller.pending!.map((p) => p.asset.id), ['a']);

      phone.access = PhoneBackupAccess.denied;
      await controller.checkLibrary();
      expect(controller.photoAccess, PhoneBackupAccess.denied);
      expect(controller.pending, isNull);

      phone.access = PhoneBackupAccess.full;
      await controller.checkLibrary();
      expect(controller.pending!.map((p) => p.asset.id), ['a']);

      phone.access = PhoneBackupAccess.denied;
      await controller.run();
      expect(controller.photoAccess, PhoneBackupAccess.denied);
      expect(controller.status.phase, PhoneBackupPhase.needsAccess);
      expect(controller.pending, isNull);
    });

    test(
      'switching accounts while checkLibrary is in flight lets the new account check and ignores stale results',
      () async {
        final listA = Completer<List<PhoneBackupAsset>>();
        var calls = 0;
        PhoneBackupAccount? current = (key: 'quark-ada', home: '/users/ada');
        final ledgerA = InMemoryPhoneBackupLedger();
        final ledgerB = InMemoryPhoneBackupLedger();
        final assetB = PhoneBackupAsset(
          id: 'b',
          modified: DateTime(2024),
          created: DateTime(2024),
        );
        final controller = build(
          account: () => current,
          openLedger: (key) async => key == 'quark-ada' ? ledgerA : ledgerB,
          listAssets: () {
            calls++;
            if (current?.key == 'quark-ada') return listA.future;
            return Future.value([assetB]);
          },
        );

        final firstA = controller.checkLibrary();
        final secondA = controller.checkLibrary();
        expect(controller.isCheckingLibrary, isTrue);
        await pumpEventQueue();
        expect(calls, 1, reason: 'same-account callers share one check');

        current = (key: 'quark-grace', home: '/users/grace');
        await controller.load();
        expect(controller.isCheckingLibrary, isFalse);
        await controller.checkLibrary();
        expect(calls, 2);
        expect(controller.isCheckingLibrary, isFalse);
        expect(controller.pending!.map((p) => p.asset.id), ['b']);

        listA.completeError(Exception('stale failure'));
        await Future.wait([firstA, secondA]);
        expect(controller.libraryError, isNull);
        expect(controller.pending!.map((p) => p.asset.id), ['b']);
      },
    );

    test(
      'libraryError clears on sign-out, account switch, and a successful run',
      () async {
        var failListing = true;
        PhoneBackupAccount? current = (key: 'quark-ada', home: '/users/ada');
        final ledgerA = InMemoryPhoneBackupLedger();
        final ledgerB = InMemoryPhoneBackupLedger();
        phone.add('a');
        final controller = build(
          account: () => current,
          openLedger: (key) async => key == 'quark-ada' ? ledgerA : ledgerB,
          listAssets: () async {
            if (failListing) throw Exception('temporary failure');
            return phone.list();
          },
        );

        await controller.checkLibrary();
        expect(controller.libraryError, isNotNull);

        current = null;
        await controller.load();
        expect(controller.libraryError, isNull);

        current = (key: 'quark-ada', home: '/users/ada');
        await controller.checkLibrary();
        expect(controller.libraryError, isNotNull);

        current = (key: 'quark-grace', home: '/users/grace');
        await controller.load();
        expect(controller.libraryError, isNull);

        await controller.checkLibrary();
        expect(controller.libraryError, isNotNull);

        failListing = false;
        await controller.run();
        expect(controller.libraryError, isNull);
      },
    );

    test(
      'switching accounts mid-run isolates sending, inICloud, and handedOff state',
      () async {
        // 1. _sending isolation
        phone.add('a');
        final ledgerA = InMemoryPhoneBackupLedger();
        final ledgerB = InMemoryPhoneBackupLedger();
        PhoneBackupAccount? current = (key: 'quark-ada', home: '/users/ada');
        final chunkStarted = Completer<void>();
        final controller1 = build(
          account: () => current,
          openLedger: (key) async => key == 'quark-ada' ? ledgerA : ledgerB,
        );
        quark.onChunk = (start) {
          if (start == 0 && !chunkStarted.isCompleted) {
            chunkStarted.complete();
          }
        };
        quark.chunkDelay = const Duration(milliseconds: 5);
        final runA = controller1.run();
        await chunkStarted.future;

        current = (key: 'quark-grace', home: '/users/grace');
        await controller1.load();
        await controller1.checkLibrary();
        expect(
          controller1.pending!.single.state,
          PhoneBackupItemState.waiting,
          reason: 'Account A uploading must not mark Account B as uploading',
        );
        await runA;

        // 2. _inICloud isolation
        final openCloud = Completer<PhoneBackupOpened>();
        current = (key: 'quark-ada', home: '/users/ada');
        final controller2 = build(
          account: () => current,
          openLedger: (key) async => key == 'quark-ada' ? ledgerA : ledgerB,
          openAsset: (_) => openCloud.future,
        );
        final runCloud = controller2.run();
        await pumpEventQueue();

        current = (key: 'quark-grace', home: '/users/grace');
        await controller2.load();
        await controller2.checkLibrary();
        openCloud.complete(const PhoneBackupInICloud());
        await runCloud;
        expect(
          controller2.pending!.single.state,
          PhoneBackupItemState.waiting,
          reason: 'Account A iCloud result must not leak into Account B',
        );

        // 3. _handedOff isolation
        phone.remove('a');
        phone.add('big', size: _bigFile);
        final handOffGate = Completer<bool>();
        final handOffStarted = Completer<void>();
        final bg = _GatedHandOffBackground(handOffStarted, handOffGate.future);
        current = (key: 'quark-ada', home: '/users/ada');
        final controller3 = build(
          background: bg,
          account: () => current,
          openLedger: (key) async => key == 'quark-ada' ? ledgerA : ledgerB,
        );
        final runHandOff = controller3.run();
        await handOffStarted.future;

        current = (key: 'quark-grace', home: '/users/grace');
        await controller3.load();
        await controller3.checkLibrary();
        handOffGate.complete(true);
        await runHandOff;
        expect(
          controller3.pending!.single.state,
          PhoneBackupItemState.waiting,
          reason: 'Account A hand-off must not leak into Account B',
        );
      },
    );

    test(
      'backUpPending does not double-count waitingOnICloud and decrements when downloaded',
      () async {
        phone.add('a');
        phone.add('b');
        phone.inICloud.add('b');
        final controller = build();
        await controller.run();
        expect(controller.status.waitingOnICloud, 1);

        await controller.backUpPending();
        expect(controller.status.waitingOnICloud, 1);

        await controller.backUpPending();
        expect(controller.status.waitingOnICloud, 1);

        phone.inICloud.remove('b');
        await controller.backUpPending();
        expect(controller.status.waitingOnICloud, 0);
        expect(controller.status.backedUp, 2);
        expect(controller.pending, isEmpty);
      },
    );

    test('off Wi-Fi run still populates pending locally after load', () async {
      phone.add('a');
      phone.onWifi = false;
      final controller = build();
      await controller.load();

      await controller.run();
      await pumpEventQueue();

      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
      expect(quark.created, isEmpty);
      expect(controller.pending!.map((p) => p.asset.id), ['a']);
    });

    test(
      'unreachable Quark during run still populates pending locally after load',
      () async {
        phone.add('a');
        final controller = build(
          listDevices: () async => throw Exception('offline'),
        );
        await controller.load();

        await controller.run();
        await pumpEventQueue();

        expect(controller.status.phase, PhoneBackupPhase.interrupted);
        expect(controller.pending!.map((p) => p.asset.id), ['a']);
      },
    );

    test(
      'reconciles status and pending when a photo or video is deleted on the Quark (#4736)',
      () async {
        phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2026, 1, 1));
        phone.add('b', name: 'VID_0002.MP4', created: DateTime(2026, 2, 1));
        final controller = build();
        await controller.run();
        expect(controller.status.total, 2);
        expect(controller.status.backedUp, 2);
        expect(controller.newestCapture, DateTime(2026, 2, 1));
        expect(controller.pending, isEmpty);

        // Video 'b' is trashed/deleted directly on the Quark.
        quark.known.remove('sha-b');
        quark.landed.removeWhere((_, v) => v == 'sha-b');

        await controller.checkLibrary();

        expect(controller.status.total, 2);
        expect(controller.status.backedUp, 1);
        expect(controller.newestCapture, DateTime(2026, 1, 1));
        expect(controller.pending!.map((p) => p.asset.id), ['b']);
        expect(
          controller.pending!.single.state,
          PhoneBackupItemState.removedFromQuark,
        );

        // Automatic backup run must not fight user deletion on Quark.
        final uploadsBefore = quark.created.length;
        await controller.run();
        expect(quark.created, hasLength(uploadsBefore));
        expect(controller.status.backedUp, 1);
        expect(controller.pending!.map((p) => p.asset.id), ['b']);

        // Explicit backUpPending re-uploads what was deleted on Quark.
        await controller.backUpPending();
        expect(controller.status.backedUp, 2);
        expect(controller.newestCapture, DateTime(2026, 2, 1));
        expect(controller.pending, isEmpty);
      },
    );

    test(
      'clears deleted-on-Quark state when a restored file reappears in known-hashes (#4736)',
      () async {
        phone.add('a', created: DateTime(2026, 1, 1));
        phone.add('b', name: 'VID_0002.MP4', created: DateTime(2026, 2, 1));
        final controller = build();
        await controller.run();

        quark.known.remove('sha-b');
        await controller.checkLibrary();
        expect(
          controller.pending!.single.state,
          PhoneBackupItemState.removedFromQuark,
        );
        expect(controller.status.backedUp, 1);

        // Restored out of Quark trash.
        quark.known.add('sha-b');
        final uploadsBefore = quark.created.length;
        await controller.checkLibrary();

        expect(quark.created, hasLength(uploadsBefore));
        expect(controller.status.backedUp, 2);
        expect(controller.newestCapture, DateTime(2026, 2, 1));
        expect(controller.pending, isEmpty);
      },
    );

    test(
      'partial Live Photo deletion flags item and re-uploads only the missing video (#4736)',
      () async {
        phone.add(
          'live',
          name: 'IMG_0001.HEIC',
          liveName: 'IMG_0001.MOV',
          created: DateTime(2026, 1, 15),
        );
        final controller = build();
        await controller.run();
        expect(controller.status.backedUp, 1);

        // Only the companion video leaves the Quark.
        quark.known.remove('sha-live-live');
        quark.landed.remove(
          'users/ada/Phone backup/Pixel 8/2026/01/IMG_0001.MOV',
        );

        await controller.checkLibrary();
        expect(controller.status.backedUp, 0);
        expect(
          controller.pending!.single.state,
          PhoneBackupItemState.removedFromQuark,
        );

        quark.created.clear();
        await controller.backUpPending();
        expect(quark.created.map((s) => s.sha256), ['sha-live-live']);
        expect(quark.created.single.fileName, 'IMG_0001.MOV');
        expect(controller.status.backedUp, 1);
        expect(controller.pending, isEmpty);
      },
    );

    test(
      'checkLibrary reconciles more than 1000 recorded hashes in batches (#4736)',
      () async {
        for (var i = 0; i < 1250; i++) {
          phone.add('asset-$i');
        }
        quark.knowEverythingBut = {'sha-asset-7', 'sha-asset-1200'};
        final controller = build();
        await controller.run();
        // Simulate deleting 2 out of 1,250 files directly on the Quark.
        quark.knowEverythingBut = {'sha-asset-7', 'sha-asset-1200'};
        quark.asked.clear();

        await controller.checkLibrary();

        expect(quark.asked.map((b) => b.length), [1000, 250]);
        expect(controller.status.total, 1250);
        expect(controller.status.backedUp, 1248);
        expect(
          controller.pending!.map((p) => p.asset.id),
          unorderedEquals(['asset-7', 'asset-1200']),
        );
      },
    );

    test(
      'offline checkLibrary preserves local ledger and sets isQuarkUnverified (#4736)',
      () async {
        phone.add('a', created: DateTime(2026, 1, 1));
        phone.add('b', created: DateTime(2026, 2, 1));
        final controller = build();
        await controller.run();

        quark.knownHashesError = http.ClientException('offline');
        await controller.checkLibrary();

        expect(controller.isQuarkUnverified, isTrue);
        expect(controller.libraryError, isNull);
        expect(controller.status.total, 2);
        expect(controller.status.backedUp, 2);
        expect(controller.pending, isEmpty);
        expect(
          ledger.entry('b', PhoneBackupFile.mainPart)!.removedOnQuark,
          isFalse,
        );

        // Quark returns with 'b' deleted.
        quark.knownHashesError = null;
        quark.known.remove('sha-b');
        await controller.checkLibrary();

        expect(controller.isQuarkUnverified, isFalse);
        expect(controller.status.backedUp, 1);
        expect(controller.pending!.map((p) => p.asset.id), ['b']);
      },
    );

    test(
      'offline run during reconciliation interrupts without wiping ledger (#4736)',
      () async {
        phone.add('a');
        phone.add('b');
        final controller = build();
        await controller.run();

        quark.knownHashesError = http.ClientException('offline');
        await controller.run();

        expect(controller.status.phase, PhoneBackupPhase.interrupted);
        expect(controller.isQuarkUnverified, isTrue);
        expect(controller.status.backedUp, 2);
        expect(
          ledger.entry('a', PhoneBackupFile.mainPart)!.removedOnQuark,
          isFalse,
        );
        expect(
          ledger.entry('b', PhoneBackupFile.mainPart)!.removedOnQuark,
          isFalse,
        );
      },
    );
  });

  group('backing up to the shared library (#4181)', () {
    const home = 'users/ada/Phone backup/Pixel 8/2024/03';
    const shared = 'groups/everyone/Shared library/Phone backup/Pixel 8';

    setUp(() {
      quark.sharedLibrary = const SharedLibrary(
        path: 'groups/everyone/Shared library',
      );
      phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
    });

    test('is off by default, and then no photo goes there', () async {
      expect(const PhoneBackupSettings().toSharedLibrary, isFalse);
      expect(PhoneBackupSettings.fromJson(const {}).toSharedLibrary, isFalse);

      await build().run();

      expect(quark.landed.keys, ['$home/IMG_0001.HEIC']);
    });

    test('on, new photos go there, on built-in storage', () async {
      // The drive chosen for the personal backup isn't even plugged in.
      settings = settings.copyWith(serial: 'USB1', toSharedLibrary: true);
      final controller = build();

      await controller.run();

      expect(quark.landed.keys, ['$shared/2024/03/IMG_0001.HEIC']);
      expect(quark.created.single.serial, isNull);
      expect(quark.dated.keys, ['$shared/2024/03/IMG_0001.HEIC']);
      expect(quark.datedSerials, [null]);
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.serial, '');
      expect(controller.status.phase, PhoneBackupPhase.finished);
    });

    test('photos already backed up stay where they are', () async {
      final controller = build();
      await controller.run();
      await controller.setToSharedLibrary(true);
      phone.add('b', name: 'IMG_0002.HEIC', created: DateTime(2024, 3, 10));

      await controller.run();

      expect(quark.landed.keys, [
        '$home/IMG_0001.HEIC',
        '$shared/2024/03/IMG_0002.HEIC',
      ]);
    });

    test('goes home once the library is turned off', () async {
      settings = settings.copyWith(toSharedLibrary: true);
      quark.sharedLibrary = const SharedLibrary.off();

      await build().run();

      expect(quark.landed.keys, ['$home/IMG_0001.HEIC']);
    });

    test('an unanswered question about the library sends nothing', () async {
      settings = settings.copyWith(toSharedLibrary: true);
      quark.sharedLibraryError = http.ClientException('no route');
      final controller = build();

      await controller.run();

      expect(quark.created, isEmpty);
      expect(controller.status.phase, PhoneBackupPhase.interrupted);

      quark.sharedLibraryError = null;
      await controller.run();
      expect(quark.landed.keys, ['$shared/2024/03/IMG_0001.HEIC']);
    });

    test('with the choice off, a run never asks about the library', () async {
      quark.sharedLibraryError = http.ClientException('no route');
      final controller = build();

      await controller.run();

      expect(quark.sharedLibraryAsked, 0);
      expect(quark.landed.keys, ['$home/IMG_0001.HEIC']);
    });

    for (final toShared in [false, true]) {
      test('an upload cut off before the choice turned '
          '${toShared ? 'on' : 'off'} is not finished there', () async {
        settings = settings.copyWith(toSharedLibrary: !toShared);
        quark.dropChunksFrom = 4;
        final controller = build();
        await controller.run();
        expect(quark.landed, isEmpty);

        quark.dropChunksFrom = null;
        await controller.setToSharedLibrary(toShared);
        await pumpEventQueue();

        expect(quark.created, hasLength(2));
        expect(quark.landed.keys, [
          if (toShared)
            '$shared/2024/03/IMG_0001.HEIC'
          else
            '$home/IMG_0001.HEIC',
        ]);
      });
    }

    test('turning it off stops the run before its next chunk', () async {
      settings = settings.copyWith(toSharedLibrary: true);
      final controller = build();
      Future<void>? turnedOff;
      quark.onChunk = (_) => turnedOff ??= controller.setToSharedLibrary(false);

      await controller.run();
      await turnedOff;
      await pumpEventQueue();

      expect(quark.landed.keys, ['$home/IMG_0001.HEIC']);
    });

    test('turning it off gives up what the phone is still sending', () async {
      phone.remove('a');
      phone.add(
        'v',
        name: 'VID_0001.MOV',
        size: _bigFile,
        created: DateTime(2024, 3, 9),
      );
      settings = settings.copyWith(toSharedLibrary: true);
      final background = _Background();
      final controller = build(background: background);
      await controller.run();
      final sent = background.handedOff.single;

      await controller.setToSharedLibrary(false);
      await pumpEventQueue();
      expect(quark.deleted, ['session-1']);

      // The uploader's next chunk finds the session gone.
      background.finish(sent.id, 404, '');
      await controller.run();

      expect(background.handedOff, hasLength(2));
      expect(quark.created.last.rootDir, home);
    });

    test('a file sent there is dated by a later run to a drive', () async {
      quark.dateError = Exception('temporarily down');
      settings = settings.copyWith(toSharedLibrary: true);
      final controller = build();
      await controller.run();
      quark.dateError = null;
      quark.devices = [_device(serial: 'USB1', name: 'Drive 1')];
      settings = settings.copyWith(serial: 'USB1', toSharedLibrary: false);

      await controller.run();

      expect(quark.dated.keys, ['$shared/2024/03/IMG_0001.HEIC']);
      expect(quark.datedSerials, [null]);
    });

    test('is offered only while there is a library', () async {
      final controller = build();
      expect(controller.offersSharedLibrary, isFalse);
      await controller.load();
      await pumpEventQueue();
      expect(controller.offersSharedLibrary, isTrue);

      quark.sharedLibraryError = http.ClientException('no route');
      await controller.refreshSharedLibrary();
      expect(controller.offersSharedLibrary, isTrue);

      quark
        ..sharedLibraryError = null
        ..sharedLibrary = const SharedLibrary.off();
      await controller.refreshSharedLibrary();
      expect(controller.offersSharedLibrary, isFalse);
    });

    test('the choice is kept', () {
      expect(
        PhoneBackupSettings.fromJson(
          const PhoneBackupSettings(toSharedLibrary: true).toJson(),
        ).toSharedLibrary,
        isTrue,
      );
    });
  });

  test('a phone name keeps nothing a folder name cannot hold', () {
    expect(
      PhoneBackupController.cleanPhoneName(' Ada/s  phone. '),
      'Ada s phone',
    );
    expect(PhoneBackupController.cleanPhoneName('..'), 'Phone');
    expect(
      PhoneBackupController.cleanPhoneName('', fallback: 'Pixel 8'),
      'Pixel 8',
    );
  });

  group('dating (#4170)', () {
    const still = 'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.HEIC';
    const video = 'users/ada/Phone backup/Pixel 8/2024/03/IMG_0001.MOV';

    test('a confirmed upload takes the photo\'s capture date', () async {
      phone.add(
        'a',
        name: 'IMG_0001.HEIC',
        created: DateTime(2024, 3, 9, 14, 30),
      );
      final controller = build();

      await controller.run();

      expect(quark.dated, {still: DateTime(2024, 3, 9, 14, 30)});
      expect(quark.datedSerials, [null]);
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isTrue);
    });

    test('a Live Photo dates its still and its video', () async {
      phone.add(
        'a',
        name: 'IMG_0001.HEIC',
        liveName: 'IMG_0001.MOV',
        created: DateTime(2024, 3, 9),
      );
      final controller = build();

      await controller.run();

      expect(quark.dated, {
        still: DateTime(2024, 3, 9),
        video: DateTime(2024, 3, 9),
      });
      expect(ledger.entry('a', PhoneBackupFile.livePart)!.dated, isTrue);
    });

    test('a file the Quark already knew is not dated', () async {
      phone.add('a');
      quark.known.add('sha-a');
      final controller = build();

      await controller.run();

      expect(quark.dateRequests, isEmpty);
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isFalse);
    });

    test('a failed date leaves the upload backed up and is retried', () async {
      phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
      phone.add('b', created: DateTime(2024, 3, 10));
      quark.dateError = Exception('the Quark went away');
      final controller = build();

      await controller.run();

      expect(quark.landed, hasLength(2));
      expect(controller.status.backedUp, 2);
      expect(controller.status.failed, 0);
      expect(controller.status.phase, PhoneBackupPhase.finished);
      expect(
        quark.dateRequests,
        hasLength(1),
        reason: 'a Quark that cannot date is not asked again this run',
      );
      expect(ledger.all.where((e) => e.dated), isEmpty);

      quark.dateError = null;
      await controller.run();

      expect(quark.created, hasLength(2), reason: 'nothing uploads again');
      expect(quark.dated, hasLength(2));
      expect(quark.dated[still], DateTime(2024, 3, 9));
      expect(ledger.all.every((e) => e.dated), isTrue);
    });

    test('one file refused does not stop the others being dated', () async {
      phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
      phone.add('b', created: DateTime(2024, 3, 10));
      quark.refuseDating.add(still);
      final controller = build();

      await controller.run();

      expect(quark.dated.keys, [
        'users/ada/Phone backup/Pixel 8/2024/03/b.jpg',
      ]);
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isFalse);
      expect(
        quark.dateRequests.where((p) => p == still),
        hasLength(1),
        reason: 'asked about once a run',
      );

      quark.refuseDating.clear();
      await controller.run();

      expect(quark.dated[still], DateTime(2024, 3, 9));
    });

    test('files backed up before dating are dated by the next run', () async {
      phone.add(
        'a',
        name: 'IMG_0001.HEIC',
        liveName: 'IMG_0001.MOV',
        created: DateTime(2024, 3, 9),
      );
      phone.add('known', created: DateTime(2024, 4, 1));
      PhoneBackupLedgerEntry older(String id, String part, String path) =>
          PhoneBackupLedgerEntry.fromJson({
            'id': id,
            'part': part,
            'modified': DateTime(2024, 1, 1).millisecondsSinceEpoch,
            'size': 10,
            'sha256': 'sha-$id',
            'path': path,
          })!;
      // Written before entries carried "dated".
      await ledger.record(older('a', PhoneBackupFile.mainPart, still));
      await ledger.record(older('a', PhoneBackupFile.livePart, video));
      await ledger.record(older('known', PhoneBackupFile.mainPart, ''));
      await ledger.record(older('gone', PhoneBackupFile.mainPart, 'x.jpg'));
      quark.known.addAll({'sha-a', 'sha-known'});
      final controller = build();

      await controller.run();

      expect(quark.created, isEmpty, reason: 'everything is backed up');
      expect(quark.dated, {
        still: DateTime(2024, 3, 9),
        video: DateTime(2024, 3, 9),
      });
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isTrue);
      expect(ledger.entry('a', PhoneBackupFile.livePart)!.dated, isTrue);

      await controller.run();

      expect(quark.dateRequests, hasLength(2), reason: 'dated once only');
    });

    test('a disconnected drive stops dating for the rest of the run', () async {
      phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
      phone.add('b', created: DateTime(2024, 3, 10));
      quark.dateError = const DriveNotConnected('set a modification time');
      final controller = build();

      await controller.run();

      expect(quark.landed, hasLength(2));
      expect(controller.status.backedUp, 2);
      expect(controller.status.phase, PhoneBackupPhase.finished);
      expect(
        quark.dateRequests,
        hasLength(1),
        reason: 'a disconnected drive stops dating for the rest of the run',
      );
      expect(ledger.all.where((e) => e.dated), isEmpty);
    });

    test(
      'duplicate photos in one run date once and are not overwritten next run',
      () async {
        phone.add(
          'a',
          name: 'IMG_0001.HEIC',
          sha: 'sha-dup',
          created: DateTime(2024, 3, 9),
        );
        phone.add(
          'b',
          name: 'IMG_0002.HEIC',
          sha: 'sha-dup',
          created: DateTime(2025, 7, 1),
        );
        final controller = build();

        await controller.run();

        expect(quark.created, hasLength(1), reason: 'uploaded once');
        expect(quark.dateRequests, [still]);
        expect(quark.dated, {still: DateTime(2024, 3, 9)});
        expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isTrue);
        expect(ledger.entry('b', PhoneBackupFile.mainPart)!.dated, isTrue);

        await controller.run();

        expect(
          quark.dateRequests,
          hasLength(1),
          reason: 'next run does not overwrite the first copy\'s date',
        );
        expect(quark.dated[still], DateTime(2024, 3, 9));
      },
    );

    test(
      'duplicate photos stay undated when dating fails for the first copy',
      () async {
        phone.add(
          'a',
          name: 'IMG_0001.HEIC',
          sha: 'sha-dup',
          created: DateTime(2024, 3, 9),
        );
        phone.add(
          'b',
          name: 'IMG_0002.HEIC',
          sha: 'sha-dup',
          created: DateTime(2025, 7, 1),
        );
        quark.refuseDating.add(still);
        final controller = build();

        await controller.run();

        expect(quark.dateRequests, [still]);
        expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isFalse);
        expect(ledger.entry('b', PhoneBackupFile.mainPart)!.dated, isFalse);
      },
    );

    test('backfill skips entries from another storage device', () async {
      quark.devices = [
        _device(serial: 'USB1', name: 'Drive 1'),
        _device(serial: 'USB2', name: 'Drive 2'),
      ];
      settings = settings.copyWith(serial: 'USB1');
      phone.add('a', name: 'IMG_0001.HEIC', created: DateTime(2024, 3, 9));
      quark.dateError = Exception('temporarily down');
      final controller = build();

      await controller.run();

      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isFalse);
      quark.dateError = null;
      quark.dateRequests.clear();

      settings = settings.copyWith(serial: 'USB2');
      phone.add('b', created: DateTime(2024, 3, 10));
      await controller.run();

      expect(quark.dateRequests, [
        'users/ada/Phone backup/Pixel 8/2024/03/b.jpg',
      ], reason: 'USB1 entry is not dated against USB2');
      expect(quark.datedSerials, ['USB2']);
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isFalse);
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.serial, 'USB1');
      expect(ledger.entry('b', PhoneBackupFile.mainPart)!.dated, isTrue);
      expect(ledger.entry('b', PhoneBackupFile.mainPart)!.serial, 'USB2');

      settings = settings.copyWith(serial: 'USB1');
      await controller.run();

      expect(quark.dated[still], DateTime(2024, 3, 9));
      expect(quark.datedSerials.last, 'USB1');
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.dated, isTrue);
      expect(ledger.entry('a', PhoneBackupFile.mainPart)!.serial, 'USB1');
    });

    test('the ledger keeps whether a file is dated and its device serial', () {
      final legacy = PhoneBackupLedgerEntry(
        assetId: 'a',
        part: PhoneBackupFile.mainPart,
        modified: DateTime(2024),
        size: 1,
        sha256: 'sha',
        path: 'p.jpg',
      );
      final onDrive = PhoneBackupLedgerEntry(
        assetId: 'b',
        part: PhoneBackupFile.mainPart,
        modified: DateTime(2024),
        size: 1,
        sha256: 'sha',
        path: 'p.jpg',
        serial: 'USB1',
      );
      final builtIn = PhoneBackupLedgerEntry(
        assetId: 'c',
        part: PhoneBackupFile.mainPart,
        modified: DateTime(2024),
        size: 1,
        sha256: 'sha',
        path: 'p.jpg',
        serial: '',
      );

      expect(legacy.toJson().containsKey('serial'), isFalse);
      expect(PhoneBackupLedgerEntry.fromJson(legacy.toJson())!.serial, isNull);
      expect(PhoneBackupLedgerEntry.fromJson(legacy.toJson())!.dated, isFalse);
      expect(
        PhoneBackupLedgerEntry.fromJson(legacy.asDated().toJson())!.dated,
        isTrue,
      );
      expect(
        PhoneBackupLedgerEntry.fromJson(onDrive.asDated().toJson())!.serial,
        'USB1',
      );
      expect(PhoneBackupLedgerEntry.fromJson(builtIn.toJson())!.serial, '');
    });
  });

  group('the connection (#5564)', () {
    late _Connection connection;

    setUp(() => connection = _Connection());

    Future<PhoneBackupController> open(
      WidgetTester tester, {
      PhoneBackupAccount? Function()? account,
    }) async {
      final controller = build(
        connection: connection,
        account: account,
        autoDispose: false,
      )..start();
      await _settle(tester);
      return controller;
    }

    for (final mode in [ConnectionMode.local, ConnectionMode.remote]) {
      testWidgets('a run that ended unreachable starts again on $mode', (
        tester,
      ) async {
        phone.add('a');
        connection.mode = ConnectionMode.offline;
        quark.knownHashesError = http.ClientException('no route');
        final controller = await open(tester);
        expect(controller.status.phase, PhoneBackupPhase.interrupted);

        quark.knownHashesError = null;
        connection.move(mode);
        await _settle(tester);

        expect(quark.landed.values, ['sha-a']);
        expect(controller.status.phase, PhoneBackupPhase.finished);
        controller.dispose();
      });
    }

    testWidgets('a run waits for the connection to settle', (tester) async {
      phone.add('a');
      connection.unsettle();
      final modes = <ConnectionMode?>[];
      quark.beforeCreateSession = () => modes.add(connection.mode);
      final controller = await open(tester);
      expect(phone.listed, 0);
      expect(controller.isRunning, isTrue);

      connection.move(ConnectionMode.remote);
      connection.settle();
      await _settle(tester);

      expect(modes, [ConnectionMode.remote]);
      expect(controller.status.phase, PhoneBackupPhase.finished);
      controller.dispose();
    });

    testWidgets('an account that changes during the wait gets the run', (
      tester,
    ) async {
      phone.add('a');
      connection.unsettle();
      var account = (key: 'quark-ada', home: '/users/ada');
      final controller = await open(tester, account: () => account);

      account = (key: 'quark-bob', home: '/users/bob');
      await controller.load();
      connection.settle();
      await _settle(tester);

      expect(quark.landed.keys.single, startsWith('users/bob/'));
      controller.dispose();
    });

    testWidgets('switching back and forth does not repeat a finished run', (
      tester,
    ) async {
      phone.add('a');
      connection.mode = ConnectionMode.local;
      final controller = await open(tester);
      expect(controller.status.phase, PhoneBackupPhase.finished);
      final listings = phone.listed;

      for (final mode in [
        ConnectionMode.offline,
        ConnectionMode.remote,
        ConnectionMode.offline,
        ConnectionMode.local,
      ]) {
        connection.move(mode);
        await _settle(tester);
      }

      expect(phone.listed, listings);
      controller.dispose();
    });

    testWidgets('switching during a run never overlaps it', (tester) async {
      phone.add('a');
      connection.mode = ConnectionMode.local;
      var switched = false;
      quark.beforeChunk = (start) {
        if (switched) return;
        switched = true;
        connection
          ..move(ConnectionMode.offline)
          ..move(ConnectionMode.remote)
          ..move(ConnectionMode.offline)
          ..move(ConnectionMode.local);
      };
      final controller = await open(tester);

      expect(switched, isTrue);
      expect(phone.listed, 1);
      expect(quark.created, hasLength(1));
      expect(controller.status.phase, PhoneBackupPhase.finished);
      controller.dispose();
    });

    testWidgets('a run failing while the Quark moves starts once more', (
      tester,
    ) async {
      phone.add('a');
      connection.mode = ConnectionMode.local;
      quark.dropChunksFrom = 4;
      quark.beforeChunk = (start) {
        if (start == 4) connection.move(ConnectionMode.remote);
      };
      final controller = await open(tester);

      expect(phone.listed, 2);
      expect(controller.status.phase, PhoneBackupPhase.interrupted);
      controller.dispose();
    });

    testWidgets('a run that stopped for Wi-Fi starts when it returns', (
      tester,
    ) async {
      phone.add('a');
      phone.onWifi = false;
      connection.mode = ConnectionMode.remote;
      final controller = await open(tester);
      await tester.pump(PhoneBackupConfig.wifiRecheckInterval);
      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);

      phone.onWifi = true;
      await tester.pump(PhoneBackupConfig.wifiRecheckInterval);
      await _settle(tester);

      expect(quark.landed.values, ['sha-a']);
      expect(controller.status.phase, PhoneBackupPhase.finished);
      controller.dispose();
    });

    testWidgets('nothing starts while the app is off screen', (tester) async {
      phone.add('a');
      connection.mode = ConnectionMode.offline;
      quark.knownHashesError = http.ClientException('no route');
      final controller = await open(tester);
      final listings = phone.listed;
      quark.knownHashesError = null;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }

      connection.move(ConnectionMode.remote);
      await _settle(tester);
      expect(phone.listed, listings);

      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await _settle(tester);
      expect(controller.status.phase, PhoneBackupPhase.finished);
      controller.dispose();
    });
  });
}

/// Lets a run's own short waits pass.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

/// How the app reaches the Quark, moved by a test.
class _Connection extends ChangeNotifier {
  ConnectionMode? mode;
  Completer<void>? _unsettled;

  Future<void> get settled => _unsettled?.future ?? Future<void>.value();

  void unsettle() => _unsettled = Completer<void>();

  void settle() => _unsettled?.complete();

  void move(ConnectionMode to) {
    mode = to;
    notifyListeners();
  }
}

const _target = UploadTarget(
  serial: '',
  name: 'Built-in storage',
  mountPoint: '/',
  isInternal: true,
);

StorageDevice _device({required String serial, required String name}) =>
    StorageDevice(
      name: name,
      devicePath: '/dev/sda1',
      mountPoint: '/mnt/$serial',
      fileSystem: 'ext4',
      totalBytes: 100,
      usedBytes: 1,
      availableBytes: 99,
      isInternal: false,
      isEnabled: true,
      serial: serial,
    );

/// What iCloud does when asked for an original.
enum _ICloud { keeps, gives, fails, hangs, noSpace }

/// The phone: its photo library and what it allows.
class _Phone {
  final Map<String, ({PhoneBackupAsset asset, List<_File> files})> _assets = {};
  final Set<String> inICloud = {};
  _ICloud iCloud = _ICloud.keeps;

  /// Every asset a download was asked for, in order.
  final List<String> downloads = [];
  int canceledDownloads = 0;

  /// The temporary copies downloads made: in all, now, and at most at once.
  int madeCopies = 0;
  int temporaryCopies = 0;
  int mostCopies = 0;

  /// Called as each download starts.
  void Function()? onDownload;
  PhoneBackupAccess access = PhoneBackupAccess.full;
  bool onWifi = true;
  bool charging = true;
  String model = 'Pixel 8';
  int accessRequests = 0;
  int notificationRequests = 0;
  int pickerOpened = 0;
  int listed = 0;
  int hashed = 0;
  int released = 0;

  /// Adds or replaces the asset [id]: ten bytes named [name], hashing to
  /// [sha], with a Live Photo video when [liveName] is given.
  void add(
    String id, {
    String? name,
    String? liveName,
    String? sha,
    DateTime? created,
    DateTime? modified,
    int size = 10,
  }) {
    _assets[id] = (
      asset: PhoneBackupAsset(
        id: id,
        modified: modified ?? DateTime(2024, 1, 1),
        created: created ?? DateTime(2024, 1, 1),
        isLivePhoto: liveName != null,
      ),
      files: [
        _File(
          PhoneBackupFile.mainPart,
          name ?? '$id.jpg',
          sha ?? 'sha-$id',
          size,
        ),
        if (liveName != null)
          _File(
            PhoneBackupFile.livePart,
            liveName,
            '${sha ?? 'sha-$id'}-live',
            size,
          ),
      ],
    );
  }

  /// Takes the asset [id] off the phone.
  void remove(String id) => _assets.remove(id);

  Future<List<PhoneBackupAsset>> list() async {
    listed++;
    return [for (final entry in _assets.values) entry.asset];
  }

  Future<PhoneBackupOpened> open(PhoneBackupAsset asset) async =>
      inICloud.contains(asset.id)
      ? const PhoneBackupInICloud()
      : _files(asset, () async => released++);

  Future<PhoneBackupDownload> download(
    PhoneBackupAsset asset, {
    required Future<void> canceled,
  }) async {
    downloads.add(asset.id);
    onDownload?.call();
    switch (iCloud) {
      case _ICloud.keeps:
        return const PhoneBackupDownloadCanceled();
      case _ICloud.fails:
        return const PhoneBackupDownloadFailed();
      case _ICloud.noSpace:
        return const PhoneBackupDownloadNoSpace();
      case _ICloud.hangs:
        await canceled;
        canceledDownloads++;
        return const PhoneBackupDownloadCanceled();
      case _ICloud.gives:
        madeCopies++;
        temporaryCopies++;
        mostCopies = mostCopies < temporaryCopies
            ? temporaryCopies
            : mostCopies;
        final files = _files(asset, () async => temporaryCopies--);
        return PhoneBackupDownloaded(files as PhoneBackupFiles);
    }
  }

  PhoneBackupOpened _files(
    PhoneBackupAsset asset,
    Future<void> Function() release,
  ) {
    final entry = _assets[asset.id];
    if (entry == null) return const PhoneBackupUnreadable();
    return PhoneBackupFiles([
      for (final file in entry.files)
        PhoneBackupFile(
          part: file.part,
          name: file.name,
          source: _Source(file.sha, file.size),
          hash: () async {
            hashed++;
            return file.sha;
          },
          path: '/container/${file.name}',
        ),
    ], release: release);
  }
}

class _File {
  const _File(this.part, this.name, this.sha, this.size);

  final String part;
  final String name;
  final String sha;
  final int size;
}

/// [size] bytes, ten unless a test asks for more, whose content is stood in
/// for by [sha], which the fake Quark reads back as the hash of whatever it
/// was sent.
class _Source extends UploadChunkSource {
  _Source(this.sha, this.size);

  final String sha;

  @override
  final int size;

  @override
  DateTime? get lastModified => null;

  @override
  Future<http.Response> putRange({
    required Uri uri,
    required Map<String, String> headers,
    required int start,
    required int end,
  }) => throw UnimplementedError('the fake Quark never sends bytes');
}

class _Session {
  _Session({
    required this.rootDir,
    required this.fileName,
    required this.totalSize,
    required this.serial,
    required this.conflict,
    required this.sha256,
    this.group,
    this.groupNames,
  });

  final String rootDir;
  final String fileName;
  final String? group;
  final List<String>? groupNames;
  final int totalSize;
  final String? serial;
  final UploadConflictChoice? conflict;
  final String? sha256;
  int offset = 0;
}

/// The Quark: the upload session API and known-hashes, in memory.
class _Quark implements ResumableUploadClient {
  final Map<String, _Session> _sessions = {};

  /// Every session opened, in order.
  final List<_Session> created = [];

  /// The household's shared library as this account sees it (#4181).
  SharedLibrary sharedLibrary = const SharedLibrary.off();
  Object? sharedLibraryError;
  int sharedLibraryAsked = 0;

  /// The ids of the sessions the phone gave up.
  final List<String> deleted = [];

  /// Every file in place: path to the hash it was verified against.
  final Map<String, String> landed = {};

  /// Hashes the Quark answers as known.
  final Set<String> known = {};

  /// When set, every hash but these is known.
  Set<String>? knowEverythingBut;

  /// Each known-hashes request.
  final List<List<String>> asked = [];

  /// Where each chunk received started.
  final List<int> chunkStarts = [];

  /// How many finished uploads still answer 422.
  int mismatches = 0;

  /// Chunks starting at or past this never arrive.
  int? dropChunksFrom;

  /// Called with where each chunk received started.
  void Function(int start)? onChunk;

  /// Called at the start of [createSession].
  void Function()? beforeCreateSession;

  /// Called inside [putChunk] before dropping or accepting the chunk.
  void Function(int start)? beforeChunk;

  /// Called each time a file lands.
  void Function()? onLanded;

  /// Forgets every session before the next chunk, once.
  bool forgetSessionsOnce = false;

  Duration chunkDelay = Duration.zero;
  List<StorageDevice> devices = [];
  int _inFlight = 0;
  int mostAtOnce = 0;

  /// Every file dated: path to the modification time it was given.
  final Map<String, DateTime> dated = {};

  /// The serial each date was set on, in order.
  final List<String?> datedSerials = [];

  /// Every path a date was asked for, in order.
  final List<String> dateRequests = [];

  /// Thrown for every date while set: a Quark that cannot date files.
  Object? dateError;

  /// Paths a date is refused for with 404.
  final Set<String> refuseDating = {};

  Future<void> setModifiedTime(
    String filePath, {
    String? serial,
    required DateTime modifiedAt,
  }) async {
    dateRequests.add(filePath);
    final error = dateError;
    if (error != null) throw error;
    if (refuseDating.contains(filePath)) throw const ApiException(404);
    dated[filePath] = modifiedAt;
    datedSerials.add(serial);
  }

  /// When set, [knownHashes] throws this instead of answering.
  Object? knownHashesError;

  Future<Set<String>> knownHashes(List<String> hashes) async {
    asked.add(hashes);
    final error = knownHashesError;
    if (error != null) throw error;
    final all = knowEverythingBut;
    return {
      for (final hash in hashes)
        if (all == null ? known.contains(hash) : !all.contains(hash)) hash,
    };
  }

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
    beforeCreateSession?.call();
    final id = 'session-${created.length + 1}';
    final session = _Session(
      rootDir: rootDir,
      fileName: fileName,
      totalSize: totalSize,
      serial: serial,
      conflict: conflict,
      sha256: sha256,
      group: group,
      groupNames: groupNames,
    );
    created.add(session);
    // The same bytes under the name are the file already there (#4212).
    final there = '$rootDir/$fileName';
    if (sha256 != null && landed[there] == sha256) {
      known.add(sha256);
      knowEverythingBut?.remove(sha256);
      return UploadSession(
        sessionId: '',
        offset: 0,
        existing: true,
        path: there,
      );
    }
    if (group != null && groupNames != null) {
      groupNumbers[group] ??= _freeNumber(rootDir, groupNames);
    }
    _sessions[id] = session;
    return UploadSession(sessionId: id, offset: 0);
  }

  /// The number each group reserved, by group id.
  final Map<String, int> groupNumbers = {};

  @override
  Future<ChunkUploadOutcome> putChunk({
    required String sessionId,
    required UploadChunkSource source,
    required int start,
    required int end,
    required int totalSize,
  }) async {
    _inFlight++;
    mostAtOnce = mostAtOnce < _inFlight ? _inFlight : mostAtOnce;
    try {
      await Future<void>.delayed(chunkDelay);
      beforeChunk?.call(start);
      final drop = dropChunksFrom;
      if (drop != null && start >= drop) {
        throw http.ClientException('connection lost');
      }
      if (forgetSessionsOnce) {
        forgetSessionsOnce = false;
        _sessions.clear();
      }
      final session = _sessions[sessionId];
      if (session == null) return const ChunkSessionGone();
      if (start != session.offset) {
        return ChunkOffsetMismatch(offset: session.offset);
      }
      chunkStarts.add(start);
      onChunk?.call(start);
      session.offset = end;
      if (end < totalSize) {
        return ChunkAccepted(offset: end, complete: false);
      }
      _sessions.remove(sessionId);
      if (mismatches > 0) {
        mismatches--;
        return const ChunkRejected(statusCode: 422, message: 'mismatch');
      }
      final group = session.group;
      final path = group == null
          ? _freePath(session.rootDir, session.fileName)
          : '${session.rootDir}/${_numbered(session.fileName, groupNumbers[group]!)}';
      final sha = (source as _Source).sha;
      landed[path] = sha;
      known.add(sha);
      knowEverythingBut?.remove(sha);
      onLanded?.call();
      return ChunkAccepted(
        offset: end,
        complete: true,
        path: path,
        sha256: sha,
      );
    } finally {
      _inFlight--;
    }
  }

  /// `dir/name`, or `dir/name (n).ext` for the first `n` that is free.
  String _freePath(String dir, String name) =>
      '$dir/${_numbered(name, _freeNumber(dir, [name]))}';

  /// The lowest `n` at which every one of [names] is free in [dir].
  int _freeNumber(String dir, List<String> names) {
    for (var n = 0; ; n++) {
      if (names.every(
        (name) => !landed.containsKey('$dir/${_numbered(name, n)}'),
      )) {
        return n;
      }
    }
  }

  static String _numbered(String name, int n) {
    if (n == 0) return name;
    final dot = name.lastIndexOf('.');
    return '${name.substring(0, dot)} ($n)${name.substring(dot)}';
  }

  @override
  Future<UploadSessionStatus?> getSession(String sessionId) async {
    final session = _sessions[sessionId];
    if (session == null) return null;
    return UploadSessionStatus(
      sessionId: sessionId,
      offset: session.offset,
      totalSize: session.totalSize,
      fileName: session.fileName,
      rootDir: session.rootDir,
    );
  }

  @override
  Future<void> deleteSession(String sessionId) async {
    _sessions.remove(sessionId);
    deleted.add(sessionId);
  }

  @override
  Future<bool> wasCanceled(String sessionId) async => false;
}

/// A file large enough to go to the background uploader in these tests.
const _bigFile = 20;

class _GatedHandOffBackground extends _Background {
  _GatedHandOffBackground(this._started, this._result);

  final Completer<void> _started;
  final Future<bool> _result;

  @override
  Future<bool> handOff({
    required String id,
    required String sessionId,
    required String path,
    required int offset,
    required int total,
    required bool wifiOnly,
    required int minFreeBytes,
    required Map<String, dynamic> tag,
  }) async {
    if (!_started.isCompleted) _started.complete();
    return _result;
  }
}

/// The phone's background work: the trigger a test fires, and an uploader
/// that holds what it is handed until a test finishes it.
class _Background implements PhoneBackupBackground {
  Future<bool> Function(PhoneBackupWake wake)? _onWake;
  VoidCallback? _onStop;
  final List<({bool enabled, bool chargingOnly, bool wifiOnly})> schedules = [];
  final List<({String title, String text, bool foreground})> reports = [];
  final List<
    ({
      String id,
      String path,
      int offset,
      int total,
      bool wifiOnly,
      int minFreeBytes,
      Map<String, dynamic> tag,
    })
  >
  handedOff = [];
  final Set<String> _inFlight = {};
  final List<PhoneBackupHandOffResult> _finished = [];

  /// Whether the uploader takes what it is handed.
  bool accept = true;

  /// Called with each id handed over.
  void Function(String id)? onHandOff;

  /// The most files held at once.
  int mostAtOnce = 0;

  /// The uploader sent [id], and [quark] confirmed its hash.
  void land(String id, _Quark quark) {
    final sha = handedOff.lastWhere((h) => h.id == id).tag['sha256'] as String;
    quark.known.add(sha);
    finish(id, 200, '{"complete":true,"path":"backup/$sha","sha256":"$sha"}');
  }

  bool get listening => _onWake != null;

  /// The phone wakes the app.
  Future<bool> wake(PhoneBackupWake wake) => _onWake!(wake);

  /// The phone takes the time back.
  void stop() => _onStop!();

  /// The uploader is done with [id], and the Quark answered [status].
  void finish(String id, int status, String body) {
    _inFlight.remove(id);
    final tag = handedOff.lastWhere((h) => h.id == id).tag;
    _finished.add(
      PhoneBackupHandOffResult(
        id: id,
        tag: tag,
        statusCode: status,
        body: body,
      ),
    );
  }

  @override
  bool isAvailable = true;

  @override
  bool canHandOff = true;

  @override
  void listen({
    required Future<bool> Function(PhoneBackupWake wake) onWake,
    required VoidCallback onStop,
  }) {
    _onWake = onWake;
    _onStop = onStop;
  }

  @override
  Future<void> schedule({
    required bool enabled,
    required bool chargingOnly,
    required bool wifiOnly,
  }) async => schedules.add((
    enabled: enabled,
    chargingOnly: chargingOnly,
    wifiOnly: wifiOnly,
  ));

  @override
  Future<void> progress({
    required String title,
    required String text,
    required bool foreground,
  }) async => reports.add((title: title, text: text, foreground: foreground));

  @override
  Future<bool> handOff({
    required String id,
    required String sessionId,
    required String path,
    required int offset,
    required int total,
    required bool wifiOnly,
    required int minFreeBytes,
    required Map<String, dynamic> tag,
  }) async {
    if (!accept) return false;
    handedOff.add((
      id: id,
      path: path,
      offset: offset,
      total: total,
      wifiOnly: wifiOnly,
      minFreeBytes: minFreeBytes,
      tag: tag,
    ));
    _inFlight.add(id);
    mostAtOnce = math.max(mostAtOnce, _inFlight.length);
    onHandOff?.call(id);
    return true;
  }

  @override
  Future<({Set<String> inFlight, List<PhoneBackupHandOffResult> finished})>
  takeHandOffs() async {
    final finished = [..._finished];
    _finished.clear();
    return (inFlight: {..._inFlight}, finished: finished);
  }
}
