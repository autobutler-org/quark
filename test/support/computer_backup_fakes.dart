import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:quark/controllers/computer_backup_controller.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/models/known_file.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/computer_background.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/services/computer_backup_ledger.dart';
import 'package:quark/services/computer_conditions.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_rules.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark_widgets/quark_widgets.dart' show UploadTarget;

/// The hash the fakes give [content].
String fakeHash(String content) => 'sha-$content';

/// The person's computer, in memory: files by path. It has no way to write,
/// so a test only has to compare [files] to know nothing was changed.
class FakeComputer implements ComputerBackupFiles {
  /// Content and modified time by path.
  final Map<String, ({String content, int modified})> files = {};

  /// Added folders that are missing or can't be opened.
  final Map<String, ComputerFolderState> states = {};

  /// Paths inside a folder that a scan cannot open.
  final Set<String> locked = {};

  /// What a scan passed over.
  final Map<String, ComputerBackupSkip> skipped = {};

  /// What the folder chooser answers next, and where it was opened.
  String? chosen;
  final List<String?> chooserOpenedIn = [];
  ComputerFolderRefusal? refusal;

  /// How often every folder was read, and what the other scans looked at.
  int scans = 0;
  final List<Map<String, Set<String>>> looks = [];
  final List<String> hashed = [];

  /// Called before a file is hashed or opened for sending.
  void Function(String path)? beforeHash;
  void Function(String path)? beforeOpen;

  void put(String path, String content, {int modified = 1000}) =>
      files[path] = (content: content, modified: modified);

  @override
  Future<String> computerName() async => 'Ada-Laptop';

  @override
  Future<Map<ComputerFolderShortcut, String>> shortcuts() async => const {
    ComputerFolderShortcut.downloads: '/home/ada/Downloads',
    ComputerFolderShortcut.documents: '/home/ada/Documents',
  };

  @override
  Future<String?> chooseFolder({String? startIn}) async {
    chooserOpenedIn.add(startIn);
    return chosen;
  }

  @override
  Future<({String? path, ComputerFolderRefusal? refusal})> checkFolder(
    String path, {
    required List<String> added,
  }) async => refusal == null
      ? (path: path, refusal: null)
      : (path: null, refusal: refusal);

  @override
  Future<ComputerBackupScan> scan(
    List<String> folders, {
    int maxFiles = ComputerBackupConfig.maxFiles,
    Map<String, Set<String>>? only,
  }) async {
    only == null ? scans++ : looks.add(only);
    final skips = ComputerBackupSkips();
    bool isAsked(String folder, String path) =>
        only == null ||
        only[folder]!.any(
          (inside) => inside.isEmpty || isWithin(path, '$folder/$inside'),
        );
    skipped.forEach((path, reason) {
      if (folders.any((f) => isWithin(path, f) && isAsked(f, path))) {
        skips.add(path, reason);
      }
    });
    final found = <ComputerFile>[];
    final scanned = <ComputerFolderScan>[];
    for (final folder in folders) {
      if (only != null && !only.containsKey(folder)) continue;
      final state = states[folder] ?? ComputerFolderState.read;
      var leftOut = 0;
      final unreadable = <String>{};
      for (final path in files.keys.toList()..sort()) {
        if (state != ComputerFolderState.read ||
            !path.startsWith('$folder/') ||
            !isAsked(folder, path) ||
            skipped.containsKey(path)) {
          continue;
        }
        final relativePath = path.substring(folder.length + 1);
        if (locked.contains(path)) {
          unreadable.add(relativePath);
          skips.add(path, ComputerBackupSkip.unreadable);
        } else if (found.length >= maxFiles) {
          leftOut++;
        } else {
          found.add(_file(folder, relativePath)!);
        }
      }
      scanned.add(
        ComputerFolderScan(
          path: folder,
          state: state,
          leftOut: leftOut,
          unreadable: unreadable,
        ),
      );
    }
    return ComputerBackupScan(files: found, folders: scanned, skips: skips);
  }

  ComputerFile? _file(String folder, String relativePath) =>
      switch (files['$folder/$relativePath']) {
        (:final content, :final modified) => ComputerFile(
          folder: folder,
          relativePath: relativePath,
          size: content.length,
          modified: modified,
        ),
        null => null,
      };

  @override
  Future<Set<String>> gone(List<ComputerFile> asked) async => {
    for (final file in asked)
      if (states[file.folder] == null &&
          !locked.contains(file.path) &&
          !files.containsKey(file.path))
        file.path,
  };

  @override
  Future<String> hash(String path, {required int size}) async {
    beforeHash?.call(path);
    hashed.add(path);
    final file = files[path];
    if (file == null) throw StateError('gone: $path');
    return fakeHash(file.content);
  }

  @override
  Future<ComputerFile?> look(ComputerFile file) async =>
      _file(file.folder, file.relativePath);

  @override
  Future<UploadChunkSource?> open(String path) async {
    beforeOpen?.call(path);
    final content = files[path]?.content;
    return content == null ? null : FakeSource(content);
  }
}

/// A file opened to be sent.
class FakeSource extends UploadChunkSource {
  FakeSource(this.content);

  final String content;

  @override
  int get size => content.length;

  @override
  DateTime? get lastModified => null;

  @override
  Future<http.Response> putRange({
    required Uri uri,
    required Map<String, String> headers,
    required int start,
    required int end,
  }) => throw UnimplementedError('the fake Quark reads content');
}

/// One session the fake Quark was asked to open.
class FakeSession {
  FakeSession(
    this.path,
    this.size,
    this.serial,
    this.conflict,
    this.sha256,
    this.baseSha256,
  );

  final String path;
  final int size;
  final String serial;
  UploadConflictChoice? conflict;
  final String? sha256;
  final String? baseSha256;
  String received = '';
}

/// The Quark: its files, upload sessions, moves and dates, in memory, with
/// the server's own rules for names already taken.
class FakeQuark implements ResumableUploadClient {
  /// Content by path, for each device.
  final Map<String, Map<String, String>> drives = {'': {}};

  /// The files on built-in storage.
  Map<String, String> get files => drives['']!;

  /// The earlier versions of each file, oldest first.
  final Map<String, List<String>> versions = {};

  /// The largest file that gets earlier versions.
  int maxVersioned = 1000;

  /// Whether replacing a file fails, for want of keeping the old copy.
  bool cannotKeep = false;

  /// Called before the last chunk lands.
  void Function()? beforeLanding;

  /// Files in the home that are known by hash, and what was asked.
  final List<KnownFile> known = [];
  final List<Set<String>> knownAsked = [];
  Object? knownError;

  final Map<String, FakeSession> _sessions = {};
  final List<FakeSession> created = [];
  final List<({String from, String to})> moves = [];
  final Map<String, DateTime> dated = {};
  int chunks = 0;

  /// Thrown by every request while set, as when the Quark is out of reach.
  Object? down;

  /// Thrown for a date while set.
  Object? dateError;

  /// Paths whose upload is refused with 400.
  final Set<String> refused = {};

  /// Drops every chunk from this byte on.
  int? dropFrom;

  /// How many uploads arrive damaged.
  int damaged = 0;

  /// Called when a file lands.
  void Function(String path)? onLanded;

  /// The most uploads open at once.
  int mostAtOnce = 0;

  List<StorageDevice> devices = [device()];

  PhotoFolders photoFolders = const PhotoFolders();
  int photoFoldersSaved = 0;
  Object? photoFoldersError;

  static const _gib = 1024 * 1024 * 1024;

  static StorageDevice device({
    String serial = '',
    int total = 1000 * _gib,
    int free = 500 * _gib,
  }) => StorageDevice(
    name: serial.isEmpty ? 'Built-in storage' : 'USB drive',
    devicePath: '/dev/$serial',
    mountPoint: '/$serial',
    fileSystem: 'ext4',
    totalBytes: total,
    usedBytes: total - free,
    availableBytes: free,
    isInternal: serial.isEmpty,
    isEnabled: true,
    serial: serial,
  );

  void _reach() {
    if (down case final error?) throw error;
  }

  Map<String, String> _drive(String? serial) => drives[serial ?? ''] ??= {};

  Future<List<StorageDevice>> listDevices() async {
    _reach();
    return devices;
  }

  Future<({bool isDir, String fileType, String name})> stat(
    String path, {
    String? serial,
  }) async {
    _reach();
    final drive = _drive(serial);
    final isDir = drive.keys.any((other) => other.startsWith('$path/'));
    if (!isDir && !drive.containsKey(path)) {
      throw const FilesRequestException(statusCode: 404, message: 'missing');
    }
    return (isDir: isDir, fileType: '', name: path.split('/').last);
  }

  Future<void> move(
    String from,
    String to, {
    String? oldDeviceSerial,
    String? newDeviceSerial,
  }) async {
    _reach();
    moves.add((from: from, to: to));
    final old = _drive(oldDeviceSerial);
    final into = _drive(newDeviceSerial);
    for (final path in old.keys.toList()) {
      if (path == from || path.startsWith('$from/')) {
        into['$to${path.substring(from.length)}'] = old.remove(path)!;
      }
    }
  }

  Future<void> setModifiedTime(
    String path, {
    String? serial,
    required DateTime modifiedAt,
  }) async {
    _reach();
    if (dateError case final error?) throw error;
    dated[path] = modifiedAt;
  }

  Future<PhotoFolders> getPhotoFolders() async {
    _reach();
    if (photoFoldersError case final error?) throw error;
    return photoFolders;
  }

  Future<PhotoFolders> setPhotoFolders(PhotoFolders folders) async {
    _reach();
    photoFoldersSaved++;
    return photoFolders = folders;
  }

  Future<Map<String, KnownFile>> knownFiles(Iterable<String> hashes) async {
    _reach();
    if (knownError case final error?) throw error;
    knownAsked.add(hashes.toSet());
    return {
      for (final file in known)
        if (hashes.contains(file.hash)) file.hash: file,
    };
  }

  static String _numbered(String path, int number) {
    final dot = path.lastIndexOf('.');
    return number == 0
        ? path
        : dot <= path.lastIndexOf('/')
        ? '${path}_($number)'
        : '${path.substring(0, dot)}_($number)${path.substring(dot)}';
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
    _reach();
    final path = '$rootDir/$fileName';
    final session = FakeSession(
      path,
      totalSize,
      serial ?? '',
      conflict,
      sha256,
      baseSha256,
    );
    created.add(session);
    if (refused.contains(path)) throw const ApiException(400);
    final drive = _drive(serial);
    if (baseSha256 != null) {
      if (conflict != UploadConflictChoice.replace) {
        throw const ApiException(400);
      }
      final current = drive[path];
      if ((serial ?? '').isNotEmpty ||
          (current != null && current.length > maxVersioned)) {
        session.conflict = UploadConflictChoice.keepBoth;
      } else if (current == null) {
        throw const ApiException(412);
      } else if (fakeHash(current) == sha256) {
        return UploadSession(
          sessionId: '',
          offset: 0,
          existing: true,
          path: path,
        );
      } else if (fakeHash(current) != baseSha256) {
        throw const ApiException(412);
      } else {
        final id = 'session-${created.length}';
        _sessions[id] = session;
        return UploadSession(sessionId: id, offset: 0);
      }
    }
    for (var n = 0; drive.containsKey(_numbered(path, n)); n++) {
      if (fakeHash(drive[_numbered(path, n)]!) == sha256) {
        return UploadSession(
          sessionId: '',
          offset: 0,
          existing: true,
          path: _numbered(path, n),
        );
      }
      if (conflict == null) throw const ApiException(409);
    }
    final id = 'session-${created.length}';
    _sessions[id] = session;
    if (_sessions.length > mostAtOnce) mostAtOnce = _sessions.length;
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
    await Future<void>.delayed(Duration.zero);
    _reach();
    if (dropFrom case final from? when start >= from) {
      throw http.ClientException('dropped');
    }
    final session = _sessions[sessionId];
    if (session == null) return const ChunkSessionGone();
    chunks++;
    // The last chunk may be repeated.
    if (end > session.received.length) {
      session.received += (source as FakeSource).content.substring(start, end);
    }
    if (end < totalSize) return ChunkAccepted(offset: end, complete: false);
    beforeLanding?.call();
    final replaces = session.conflict == UploadConflictChoice.replace;
    if (replaces && cannotKeep) {
      return const ChunkRejected(statusCode: 500, message: 'not kept');
    }
    _sessions.remove(sessionId);
    if (damaged > 0 || fakeHash(session.received) != session.sha256) {
      damaged--;
      return const ChunkRejected(statusCode: 422, message: '');
    }
    final drive = _drive(session.serial);
    if (replaces) {
      final current = drive[session.path];
      if (current == null || fakeHash(current) != session.baseSha256) {
        return const ChunkRejected(statusCode: 412, message: '');
      }
      (versions[session.path] ??= []).add(current);
      drive.remove(session.path);
    }
    var n = 0;
    while (drive.containsKey(_numbered(session.path, n))) {
      n++;
    }
    final path = _numbered(session.path, n);
    drive[path] = session.received;
    onLanded?.call(path);
    return ChunkAccepted(
      offset: end,
      complete: true,
      path: path,
      sha256: session.sha256,
    );
  }

  @override
  Future<UploadSessionStatus?> getSession(String sessionId) async {
    _reach();
    final session = _sessions[sessionId];
    return session == null
        ? null
        : UploadSessionStatus(
            sessionId: sessionId,
            offset: session.received.length,
            totalSize: session.size,
            fileName: session.path.split('/').last,
            rootDir: '',
          );
  }

  @override
  Future<void> deleteSession(String sessionId) async =>
      _sessions.remove(sessionId);

  @override
  Future<bool> wasCanceled(String sessionId) async => false;
}

/// What the computer says about its network and battery, as a test sets it.
class FakeConditions extends ComputerConditions {
  void set({bool? isMetered, bool? isSavingPower}) =>
      report(isMetered: isMetered, isSavingPower: isSavingPower);

  void wake() => woke();
}

/// One computer, one Quark and what the app keeps between runs. [build]
/// makes a controller over them, a second one being the app started again.
class ComputerBackupBench {
  final FakeComputer computer = FakeComputer();
  final FakeQuark quark = FakeQuark();
  final ComputerBackupLedger ledger = ComputerBackupLedger();
  final InMemoryUploadSessionStore sessions = InMemoryUploadSessionStore();
  ComputerBackupSettings settings = const ComputerBackupSettings();
  ({String key, String home})? account = (key: 'quark-ada', home: '/users/ada');
  bool isAdmin = true;
  bool isOffline = false;

  /// What the Quark was told, oldest first, and what it answers instead.
  final List<ComputerBackupReport> reports = [];
  Object? reportError;

  /// Tells the time instead of [now] while set.
  DateTime Function()? clock;
  final FakeConditions conditions = FakeConditions();
  UploadTarget? picked;
  DateTime now = DateTime(2026, 12, 26, 9);

  /// Settings with backup on and [folders] added, by path. Each is
  /// [confirmed] unless told otherwise.
  void backUp(List<String> folders, {bool confirmed = true}) {
    settings = ComputerBackupSettings(
      enabled: true,
      serial: '',
      computerName: 'Ada-Laptop',
      folders: [
        for (final path in folders)
          ComputerBackupFolder(
            path: path,
            name: path.split('/').last,
            confirmed: confirmed,
          ),
      ],
      folderNames: {for (final path in folders) path: path.split('/').last},
    );
  }

  ComputerBackupController build({
    int maxFiles = 100000,
    bool isSupported = true,
  }) => ComputerBackupController(
    files: () => computer,
    client: quark,
    stat: quark.stat,
    move: quark.move,
    setModifiedTime: quark.setModifiedTime,
    listDevices: quark.listDevices,
    resolveSerial: ({required pick, bool chooseDevice = false}) async =>
        picked?.serial,
    getPhotoFolders: quark.getPhotoFolders,
    setPhotoFolders: quark.setPhotoFolders,
    knownFiles: quark.knownFiles,
    conditions: conditions,
    isOffline: () => isOffline,
    openLedger: (_) async => ledger,
    openSessions: (_) async => sessions,
    loadSettings: (_) async => settings,
    saveSettings: (_, saved) async => settings = saved,
    sendReport: (_, report) async {
      if (reportError case final error?) throw error;
      reports.add(report);
    },
    deviceId: () async => 'this-computer',
    account: () => account,
    isAdmin: () => isAdmin,
    isSupported: () => isSupported,
    now: () => clock?.call() ?? now,
    maxVersionedBytes: quark.maxVersioned,
    maxFiles: maxFiles,
    chunkSizeBytes: 4,
    chunkRetryBackoff: Duration.zero,
  );
}

/// A computer as the Quark lists it, with 12 files backed up.
ComputerBackup fakeComputerBackup(
  String id, {
  String name = 'Laptop',
  ComputerBackupState state = ComputerBackupState.upToDate,
  DateTime? reportedAt,
}) => ComputerBackup(
  id: id,
  state: state,
  filesTotal: 12,
  targetDriveOnline: true,
  reportedAt: reportedAt ?? DateTime(2026, 12, 26, 8),
  report: ComputerBackupReport(
    name: name,
    backupEnabled: true,
    filesBackedUp: 12,
    filesLeft: 0,
    filesFailed: 0,
    filesDeletedOnQuark: 0,
    folders: 1,
    foldersMissing: 0,
    foldersUnreadable: 0,
    lastFinishedAt: DateTime(2026, 12, 26, 8),
  ),
);

/// A computer that can keep Quark running with its window closed (#5578).
class FakeBackground implements ComputerBackground {
  @override
  bool isSupported = true;
  bool startsAtLogin = false;
  int entryWrites = 0;
  bool isVisible = true;
  bool isNoticeQuiet = false;
  Object? hideError;

  /// Whether the app is asked to quit rather than to close its window.
  bool isQuitting = false;

  /// What a newer Quark calls to take over.
  void Function()? makeRoom;

  @override
  void listen(void Function() onMakeRoom) => makeRoom = onMakeRoom;

  /// What answers the notice on the screen, null while there is none.
  void Function(BackgroundNoticeChoice choice)? notice;

  @override
  Future<void> setStartsAtLogin(bool starts) async {
    startsAtLogin = starts;
    entryWrites++;
  }

  @override
  Future<bool> hideWindow() async {
    if (hideError case final error?) throw error;
    if (isQuitting) return false;
    isVisible = false;
    return true;
  }

  @override
  Future<void> showWindow() async => isVisible = true;

  @override
  Future<void> showNotice({
    required String title,
    required String body,
    required String openLabel,
    required String quitLabel,
    required void Function(BackgroundNoticeChoice choice) onChoice,
    bool quiet = false,
  }) async {
    notice = onChoice;
    isNoticeQuiet = quiet;
  }

  @override
  Future<void> hideNotice() async => notice = null;
}
