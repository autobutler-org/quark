import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/phone_backup_background.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  late _Phone phone;
  late _Quark quark;
  late InMemoryPhoneBackupLedger ledger;
  late InMemoryUploadSessionStore sessions;
  late PhoneBackupSettings settings;
  late _Lock lock;
  late List<PhoneBackupSettings?> scheduled;
  late int notificationRequests;
  PhoneBackupAccount? account;

  setUp(() {
    lock = _Lock();
    scheduled = [];
    notificationRequests = 0;
    account = (key: 'quark-ada', home: '/users/ada');
    phone = _Phone();
    quark = _Quark();
    ledger = InMemoryPhoneBackupLedger();
    sessions = InMemoryUploadSessionStore();
    settings = const PhoneBackupSettings(
      enabled: true,
      serial: '',
      phoneName: 'Pixel 8',
    );
  });

  PhoneBackupController build() {
    final controller = PhoneBackupController(
      client: quark,
      knownHashes: quark.knownHashes,
      access: ({bool request = false}) async {
        if (request) phone.accessRequests++;
        return phone.access;
      },
      chooseAllowedPhotos: () async => phone.pickerOpened++,
      listAssets: phone.list,
      openAsset: phone.open,
      isOnWifi: () async => phone.onWifi,
      isCharging: () async => phone.charging,
      deviceModel: () async => phone.model,
      listDevices: () async {
        if (quark.devicesError) throw Exception('the Quark is not there');
        return quark.devices;
      },
      resolveSerial: ({required pick, bool chooseDevice = false}) async =>
          (await pick(const [], _target, null))?.serial,
      openLedger: (_) async => ledger,
      openSessions: (_) async => sessions,
      loadSettings: (_) async => settings,
      saveSettings: (_, saved) async => settings = saved,
      account: () => account,
      isSupported: () => true,
      tryLock: lock.tryLock,
      unlock: lock.unlock,
      schedule: (settings) async => scheduled.add(settings),
      requestNotifications: () async => notificationRequests++,
      now: () => DateTime(2026, 12, 2, 9),
      chunkSizeBytes: 4,
      chunkRetryBackoff: Duration.zero,
    );
    addTearDown(controller.dispose);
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
    expect(quark.asked, hasLength(1), reason: 'nothing left to ask about');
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

  test('an original only in iCloud is counted and skipped', () async {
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

  test('Only while charging holds a run off the charger', () async {
    phone.add('a');
    phone.charging = false;
    settings = settings.copyWith(chargingOnly: true);
    final controller = build();

    await controller.run();

    expect(phone.listed, 0);
    expect(controller.status.phase, PhoneBackupPhase.waitingForCharger);

    await controller.setChargingOnly(false);
    await pumpEventQueue();

    expect(settings.chargingOnly, isFalse);
    expect(quark.landed, hasLength(1));
    expect(controller.status.phase, PhoneBackupPhase.finished);
  });

  test(
    'tells Android when to wake a run, and signing out cancels it',
    () async {
      final controller = build();

      await controller.load();
      expect(scheduled.last?.enabled, isTrue);
      expect(scheduled.last?.wifiOnly, isTrue);
      expect(scheduled.last?.chargingOnly, isFalse);

      await controller.setChargingOnly(true);
      expect(scheduled.last?.chargingOnly, isTrue);

      await controller.setWifiOnly(false);
      expect(scheduled.last?.wifiOnly, isFalse);

      account = null;
      await controller.load();
      expect(scheduled.last, isNull);
    },
  );

  test('a run gives the lock back however it ends', () async {
    phone.add('a');
    quark.devicesError = true;
    final controller = build();

    await controller.run();

    expect(controller.status.phase, PhoneBackupPhase.interrupted);
    expect(lock.taken, 1);
    expect(lock.held, isFalse);
  });

  group('a background wake', () {
    List<({String text, bool foreground})> reports = [];

    Future<void> wake(PhoneBackupController controller) {
      reports = [];
      return PhoneBackupBackground.wake(
        controller,
        report: ({required title, required text, required foreground}) async {
          expect(title, 'Phone backup');
          reports.add((text: text, foreground: foreground));
        },
      );
    }

    test('makes the same run and reports its progress', () async {
      for (var i = 0; i < 12; i++) {
        phone.add('a$i');
      }
      final controller = build();

      await wake(controller);

      expect(quark.landed, hasLength(12));
      expect(ledger.entries, hasLength(12));
      expect(controller.status.phase, PhoneBackupPhase.finished);
      expect(scheduled.last?.enabled, isTrue, reason: 'it loads the settings');
      expect(reports.first, (
        text: 'Backing up 0 of 12 to your Quark',
        foreground: true,
      ));
      expect(reports.last, (
        text: 'Backing up 12 of 12 to your Quark',
        foreground: false,
      ));
      expect(lock.held, isFalse);
    });

    test('a short run asks for no foreground service', () async {
      phone.add('a');
      final controller = build();

      await wake(controller);

      expect(quark.landed, hasLength(1));
      expect(reports.map((r) => r.foreground), everyElement(isFalse));
    });

    test('waits for Wi-Fi when Wi-Fi only is on', () async {
      phone.add('a');
      phone.onWifi = false;
      final controller = build();

      await wake(controller);

      expect(phone.listed, 0);
      expect(quark.created, isEmpty);
      expect(reports, isEmpty);
      expect(controller.status.phase, PhoneBackupPhase.waitingForWifi);
    });

    test('waits for a charger when Only while charging is on', () async {
      phone.add('a');
      phone.charging = false;
      settings = settings.copyWith(chargingOnly: true);
      final controller = build();

      await wake(controller);

      expect(phone.listed, 0);
      expect(quark.created, isEmpty);
      expect(controller.status.phase, PhoneBackupPhase.waitingForCharger);

      phone.charging = true;
      await wake(build());

      expect(quark.landed, hasLength(1));
    });

    test('never overlaps a run the app is making', () async {
      phone.add('a');
      phone.add('b');
      final app = build();
      final gate = phone.listGate = Completer<void>();

      final appRun = app.run();
      await pumpEventQueue();
      expect(lock.held, isTrue);

      await wake(build());

      expect(phone.listed, 1, reason: 'only the app listed the library');
      expect(reports, isEmpty);

      gate.complete();
      await appRun;
      expect(quark.landed, hasLength(2));
      expect(lock.held, isFalse);

      // With the app done, the next wake runs, and finds nothing to send.
      await wake(build());
      expect(phone.listed, 2);
      expect(quark.created, hasLength(2));
    });

    test('the app does not start a run while a wake is going', () async {
      phone.add('a');
      final background = build();
      final gate = phone.listGate = Completer<void>();

      final wakeRun = wake(background);
      await pumpEventQueue();
      await build().run();

      expect(phone.listed, 1);

      gate.complete();
      await wakeRun;
      expect(quark.landed, hasLength(1));
      expect(lock.held, isFalse);
    });

    test('Android stopping the work cancels the run', () async {
      phone.add('a');
      phone.add('b');
      phone.add('c');
      final controller = build();
      quark.onLanded = controller.cancel;

      await wake(controller);

      expect(quark.landed.values, isNot(contains('sha-c')));
      expect(ledger.entry('c', PhoneBackupFile.mainPart), isNull);
      expect(controller.status.phase, PhoneBackupPhase.interrupted);
      expect(lock.held, isFalse);

      await controller.run();
      expect(phone.listed, 1, reason: 'a canceled controller runs no more');
    });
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
      expect(settings.chargingOnly, isFalse);
      expect(quark.landed, hasLength(1));
      expect(notificationRequests, 1);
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

/// The phone: its photo library and what it allows.
class _Phone {
  final Map<String, ({PhoneBackupAsset asset, List<_File> files})> _assets = {};
  final Set<String> inICloud = {};
  PhoneBackupAccess access = PhoneBackupAccess.full;
  bool onWifi = true;
  bool charging = true;

  /// Holds [list] until it completes, so a test can catch a run mid-way.
  Completer<void>? listGate;
  String model = 'Pixel 8';
  int accessRequests = 0;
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
  }) {
    _assets[id] = (
      asset: PhoneBackupAsset(
        id: id,
        modified: modified ?? DateTime(2024, 1, 1),
        created: created ?? DateTime(2024, 1, 1),
        isLivePhoto: liveName != null,
      ),
      files: [
        _File(PhoneBackupFile.mainPart, name ?? '$id.jpg', sha ?? 'sha-$id'),
        if (liveName != null)
          _File(PhoneBackupFile.livePart, liveName, '${sha ?? 'sha-$id'}-live'),
      ],
    );
  }

  Future<List<PhoneBackupAsset>> list() async {
    listed++;
    await listGate?.future;
    return [for (final entry in _assets.values) entry.asset];
  }

  Future<PhoneBackupOpened> open(PhoneBackupAsset asset) async {
    if (inICloud.contains(asset.id)) return const PhoneBackupInICloud();
    final entry = _assets[asset.id];
    if (entry == null) return const PhoneBackupUnreadable();
    return PhoneBackupFiles([
      for (final file in entry.files)
        PhoneBackupFile(
          part: file.part,
          name: file.name,
          source: _Source(file.sha),
          hash: () async {
            hashed++;
            return file.sha;
          },
        ),
    ], release: () async => released++);
  }
}

class _File {
  const _File(this.part, this.name, this.sha);

  final String part;
  final String name;
  final String sha;
}

/// Ten bytes whose content is stood in for by [sha], which the fake Quark
/// reads back as the hash of whatever it was sent.
class _Source extends UploadChunkSource {
  _Source(this.sha);

  final String sha;

  @override
  int get size => 10;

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
  });

  final String rootDir;
  final String fileName;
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

  /// Called each time a file lands.
  void Function()? onLanded;

  /// Forgets every session before the next chunk, once.
  bool forgetSessionsOnce = false;

  Duration chunkDelay = Duration.zero;
  List<StorageDevice> devices = [];
  bool devicesError = false;
  int _inFlight = 0;
  int mostAtOnce = 0;

  Future<Set<String>> knownHashes(List<String> hashes) async {
    asked.add(hashes);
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
  }) async {
    final id = 'session-${created.length + 1}';
    final session = _Session(
      rootDir: rootDir,
      fileName: fileName,
      totalSize: totalSize,
      serial: serial,
      conflict: conflict,
      sha256: sha256,
    );
    _sessions[id] = session;
    created.add(session);
    return UploadSession(sessionId: id, offset: 0);
  }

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
      final path = _freePath(session.rootDir, session.fileName);
      final sha = (source as _Source).sha;
      landed[path] = sha;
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
  String _freePath(String dir, String name) {
    final dot = name.lastIndexOf('.');
    for (var n = 0; ; n++) {
      final numbered = n == 0
          ? name
          : '${name.substring(0, dot)} ($n)${name.substring(dot)}';
      if (!landed.containsKey('$dir/$numbered')) return '$dir/$numbered';
    }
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
  }

  @override
  Future<bool> wasCanceled(String sessionId) async => false;
}

/// The process-wide lock both engines share, as `PhoneBackupLock.kt` keeps
/// it.
class _Lock {
  bool held = false;
  int taken = 0;

  Future<bool> tryLock() async {
    if (held) return false;
    held = true;
    taken++;
    return true;
  }

  Future<void> unlock() async => held = false;
}
