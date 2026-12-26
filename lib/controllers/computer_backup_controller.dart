import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/phone_backup_controller.dart'
    show PhoneBackupAccount, PhoneBackupController, PhoneBackupDevicePicker;
import 'package:quark/models/computer_backup.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/services/computer_backup_ledger.dart';
import 'package:quark/services/computer_backup_prefs.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/verified_uploader.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_rules.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/upload_config.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark/utils/upload_session_record.dart';

/// Backs up the folders a person chooses on their computer to the Quark
/// (#5574), and holds the settings for it. `docs/design/computer-backup.md`
/// is the design.
///
/// It is a copy, not a sync. Files go from the computer to
/// `Computer backup/<computer name>/<folder>/…` in the account's home.
/// Nothing on the computer is ever written, changed or deleted, and a file
/// deleted on the computer stays on the Quark.
///
/// A [run] lists the folders, skips every file whose size and time the
/// record says were already sent, and hashes and uploads the rest. A file
/// enters the record only once the Quark has verified its hash. A run stops
/// to ask before the first copy from a folder, when the Quark has a folder
/// under this computer's name that this computer did not make, and when the
/// computer's own folder is gone; [status] says which, and [confirmCopy],
/// [useExistingFolder] and [backUpAgain] are the answers.
///
/// It does nothing until [run] is called. Every service call is a
/// constructor parameter, so a test passes fakes.
class ComputerBackupController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller. The defaults are the real computer and the real
  /// Quark.
  ComputerBackupController({
    ComputerBackupFiles Function() files = ComputerBackupFiles.new,
    ResumableUploadClient? client,
    Future<({bool isDir, String fileType, String name})> Function(
          String path, {
          String? serial,
        })
        stat =
        FilesService.statFile,
    Future<void> Function(
          String oldPath,
          String newPath, {
          String? oldDeviceSerial,
          String? newDeviceSerial,
        })
        move =
        FilesService.moveFile,
    Future<void> Function(
          String path, {
          String? serial,
          required DateTime modifiedAt,
        })
        setModifiedTime =
        FilesService.setModifiedTime,
    Future<List<StorageDevice>> Function() listDevices = listDevicesFresh,
    Future<String?> Function({
          required PhoneBackupDevicePicker pick,
          bool chooseDevice,
        })
        resolveSerial =
        resolveUploadSerial,
    Future<PhotoFolders> Function() getPhotoFolders =
        SettingsService.getMyPhotoFolders,
    Future<PhotoFolders> Function(PhotoFolders folders) setPhotoFolders =
        SettingsService.setMyPhotoFolders,
    Future<ComputerBackupLedger> Function(String accountKey) openLedger =
        openComputerBackupLedger,
    Future<UploadSessionStore> Function(String accountKey) openSessions =
        ComputerBackupPrefs.openSessions,
    Future<ComputerBackupSettings> Function(String accountKey) loadSettings =
        ComputerBackupPrefs.loadSettings,
    Future<void> Function(String accountKey, ComputerBackupSettings settings)
        saveSettings =
        ComputerBackupPrefs.saveSettings,
    PhoneBackupAccount? Function() account =
        PhoneBackupController.signedInAccount,
    bool Function()? isAdmin,
    bool Function() isSupported = runsOnComputer,
    DateTime Function() now = DateTime.now,
    int maxFiles = ComputerBackupConfig.maxFiles,
    int chunkSizeBytes = UploadConfig.chunkSizeBytes,
    Duration chunkRetryBackoff = UploadConfig.chunkRetryBackoff,
  }) : _makeFiles = files,
       _client = client ?? ResumableUploadService.instance,
       _stat = stat,
       _move = move,
       _setModifiedTime = setModifiedTime,
       _listDevices = listDevices,
       _resolveSerial = resolveSerial,
       _getPhotoFolders = getPhotoFolders,
       _setPhotoFolders = setPhotoFolders,
       _openLedger = openLedger,
       _openSessions = openSessions,
       _loadSettings = loadSettings,
       _saveSettings = saveSettings,
       _account = account,
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _isSupported = isSupported,
       _now = now,
       _maxFiles = maxFiles,
       _chunkSizeBytes = chunkSizeBytes,
       _chunkRetryBackoff = chunkRetryBackoff;

  /// The app's one controller, so a run goes on when Settings is closed.
  static final ComputerBackupController instance = ComputerBackupController();

  /// Whether this is the Linux app, the only desktop app there is so far.
  /// macOS and Windows are #5580's.
  static bool runsOnComputer() =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

  final ComputerBackupFiles Function() _makeFiles;
  late final ComputerBackupFiles _files = _makeFiles();
  final ResumableUploadClient _client;
  final Future<({bool isDir, String fileType, String name})> Function(
    String path, {
    String? serial,
  })
  _stat;
  final Future<void> Function(
    String oldPath,
    String newPath, {
    String? oldDeviceSerial,
    String? newDeviceSerial,
  })
  _move;
  final Future<void> Function(
    String path, {
    String? serial,
    required DateTime modifiedAt,
  })
  _setModifiedTime;
  final Future<List<StorageDevice>> Function() _listDevices;
  final Future<String?> Function({
    required PhoneBackupDevicePicker pick,
    bool chooseDevice,
  })
  _resolveSerial;
  final Future<PhotoFolders> Function() _getPhotoFolders;
  final Future<PhotoFolders> Function(PhotoFolders folders) _setPhotoFolders;
  final Future<ComputerBackupLedger> Function(String accountKey) _openLedger;
  final Future<UploadSessionStore> Function(String accountKey) _openSessions;
  final Future<ComputerBackupSettings> Function(String accountKey)
  _loadSettings;
  final Future<void> Function(
    String accountKey,
    ComputerBackupSettings settings,
  )
  _saveSettings;
  final PhoneBackupAccount? Function() _account;
  final bool Function() _isAdmin;
  final bool Function() _isSupported;
  final DateTime Function() _now;
  final int _maxFiles;
  final int _chunkSizeBytes;
  final Duration _chunkRetryBackoff;

  ComputerBackupSettings _settings = const ComputerBackupSettings();
  ComputerBackupStatus _status = const ComputerBackupStatus();
  Map<ComputerFolderShortcut, String> _shortcuts = const {};
  String? _deviceName;

  /// What the last scan said about each added folder, by path.
  Map<String, ComputerFolderScan> _scanned = const {};

  /// The account whose settings and record are open, and those.
  String? _openKey;
  Future<void>? _opening;
  ComputerBackupLedger? _ledger;
  UploadSessionStore? _sessions;

  Future<void>? _current;
  bool _stopRequested = false;

  /// Whether this platform offers folder backup. Settings hides the section
  /// where it does not.
  bool get isSupported => _isSupported();

  /// The signed-in account's settings, the defaults until [load] has read
  /// them.
  ComputerBackupSettings get settings => _settings;

  /// Where the backup stands.
  ComputerBackupStatus get status => _status;

  /// The folders to offer as shortcuts: those the system has, less any
  /// already added.
  Map<ComputerFolderShortcut, String> get shortcuts => {
    for (final MapEntry(:key, :value) in _shortcuts.entries)
      if (!_settings.folders.any((folder) => folder.path == value)) key: value,
  };

  /// The chosen storage device's name, null when it is not known.
  String? get deviceName => _deviceName;

  /// Whether the account may choose which drive the backup goes to. Everyone
  /// else backs up to built-in storage, the only place they may write.
  bool get canChooseDevice => _isAdmin();

  /// What the last run found out about the added folder at [path], null
  /// before one has.
  ComputerFolderScan? scanOf(String path) => _scanned[path];

  /// Reads the signed-in account's settings and record. Reads none of the
  /// person's folders.
  Future<void> load() async {
    if (!_isSupported()) return;
    final account = _account();
    if (account == null) {
      _forgetAccount();
      notifyListeners();
      return;
    }
    await _open(account);
    if (!_isOpen(account)) return;
    final shortcuts = await _files.shortcuts();
    if (!_isOpen(account)) return;
    _shortcuts = shortcuts;
    notifyListeners();
    await _refreshDeviceName();
  }

  void _forgetAccount() {
    _openKey = null;
    _opening = null;
    _ledger = null;
    _sessions = null;
    _settings = const ComputerBackupSettings();
    _status = const ComputerBackupStatus();
    _scanned = const {};
    _deviceName = null;
  }

  bool _isOpen(PhoneBackupAccount account) =>
      _openKey == account.key && _account()?.key == account.key;

  /// Opens [account]'s settings, record and sessions, once however many ask.
  Future<void> _open(PhoneBackupAccount account) {
    final opening = _opening;
    if (opening != null && _openKey == account.key) return opening;
    _forgetAccount();
    _openKey = account.key;
    return _opening = () async {
      try {
        final settings = await _loadSettings(account.key);
        final ledger = await _openLedger(account.key);
        final sessions = await _openSessions(account.key);
        if (_openKey != account.key) return;
        _settings = settings;
        _ledger = ledger;
        _sessions = sessions;
        _status = ComputerBackupStatus(lastRun: ledger.lastRun);
      } catch (_) {
        if (_openKey == account.key) _opening = null;
        rethrow;
      }
    }();
  }

  Future<void> _refreshDeviceName() async {
    final serial = _settings.serial;
    if (serial == null || serial.isEmpty) {
      _deviceName = null;
      return notifyListeners();
    }
    try {
      final devices = await _listDevices();
      _deviceName = devices
          .where((device) => device.serial == serial)
          .firstOrNull
          ?.name;
    } catch (e) {
      debugPrint('[computer_backup_controller.dart] Cannot name it: $e');
    }
    notifyListeners();
  }

  Future<void> _save(ComputerBackupSettings settings) async {
    final key = _openKey;
    if (key == null) return;
    _settings = settings;
    notifyListeners();
    await _saveSettings(key, settings);
  }

  /// Turns backup on or off. Turning it on asks [pick] for a storage device
  /// when an admin has a choice and no default, and names the computer.
  /// Nothing is copied yet. Turning it off stops a run that is going, and
  /// deletes nothing.
  ///
  /// Backup stays off when the person dismisses the device picker. Throws
  /// when the storage devices cannot be listed.
  Future<void> setEnabled(
    bool enabled, {
    required PhoneBackupDevicePicker pick,
  }) async {
    if (!enabled) {
      stop();
      return _save(_settings.copyWith(enabled: false));
    }
    final account = _account();
    if (account == null) return;
    await _open(account);
    final serial = !_isAdmin()
        ? ''
        : _settings.serial ?? await _resolveSerial(pick: pick);
    if (serial == null) return;
    final name = _settings.computerName.isEmpty
        ? cleanComputerName(await _files.computerName())
        : _settings.computerName;
    await _save(
      _settings.copyWith(enabled: true, serial: serial, computerName: name),
    );
    await _refreshDeviceName();
    try {
      await _leaveOutOfPhotos(account);
    } catch (e) {
      // The next run tries again before it sends anything.
      debugPrint('[computer_backup_controller.dart] Photos not told: $e');
    }
  }

  /// Asks [pick] which storage device the backup goes to. What is on the old
  /// one stays there, and the next run copies everything to the new one,
  /// after saying how much that is: the old one may be broken or gone. Throws
  /// when the devices cannot be listed.
  Future<void> chooseDevice({required PhoneBackupDevicePicker pick}) async {
    if (_status.isBusy || !_isAdmin()) return;
    final serial = await _resolveSerial(pick: pick, chooseDevice: true);
    if (serial == null || serial == _settings.serial) return;
    await _save(_settings.copyWith(serial: serial, folders: _unconfirmed()));
    decline();
    await _refreshDeviceName();
  }

  /// Asks the person for a folder, starting in [startIn], and adds it.
  /// Answers why it can't be added, or null when it was or they canceled.
  Future<ComputerFolderRefusal?> addFolder({String? startIn}) async {
    final chosen = await _files.chooseFolder(startIn: startIn);
    if (chosen == null || chosen.isEmpty) return null;
    final (:path, :refusal) = await _files.checkFolder(
      chosen,
      added: [for (final folder in _settings.folders) folder.path],
    );
    if (path == null) return refusal;
    final names = _settings.folderNames;
    final name =
        names[path] ??
        uniqueFolderName(cleanFolderName(path.split('/').last), names.values);
    await _save(
      _settings.copyWith(
        folders: [
          ..._settings.folders,
          ComputerBackupFolder(path: path, name: name),
        ],
        folderNames: {...names, path: name},
      ),
    );
    decline();
    return null;
  }

  /// Stops backing up the folder at [path]. Its copies stay on the Quark.
  Future<void> removeFolder(String path) async {
    await _save(
      _settings.copyWith(
        folders: [
          for (final folder in _settings.folders)
            if (folder.path != path) folder,
        ],
      ),
    );
    decline();
  }

  /// Names this computer [name]. Characters a folder name cannot hold are
  /// replaced, and an empty name is left as it was. What the Quark already
  /// holds moves to the new name with it.
  ///
  /// Throws a [MessageException] when the Quark already has a backup under
  /// that name, and what the request threw when the Quark did not answer.
  Future<void> setComputerName(String name) async {
    final account = _account();
    final ledger = _ledger;
    final cleaned = cleanComputerName(name, fallback: _settings.computerName);
    if (_status.isBusy ||
        account == null ||
        ledger == null ||
        cleaned == _settings.computerName) {
      return;
    }
    final serial = _settings.serial ?? '';
    final from = _root(account, _settings.computerName);
    final to = _root(account, cleaned);
    if (_settings.claimed == _claim(account) &&
        await _isOnQuark(from, serial)) {
      if (await _isOnQuark(to, serial)) {
        throw const MessageException(Errors.computerNameTaken);
      }
      await _move(from, to, oldDeviceSerial: serial, newDeviceSerial: serial);
      await ledger.recordFolderMove(from, to, serial: serial);
      await _save(
        _settings.copyWith(
          computerName: cleaned,
          claimed: ComputerBackupSettings.claimOf(serial, to),
        ),
      );
    } else {
      await _save(_settings.copyWith(computerName: cleaned));
    }
    decline();
  }

  /// [name] as a folder name: no separators or characters a drive cannot
  /// hold, no leading or trailing dots and spaces. [fallback] when nothing is
  /// left.
  static String cleanComputerName(String name, {String fallback = 'Computer'}) {
    final cleaned = cleanFolderName(
      name.replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'^[. ]+'), ''),
    );
    return name.trim().isEmpty ? fallback : cleaned;
  }

  /// Copies whatever the Quark does not hold yet, or stops at the first
  /// question for the person. While a run is going, answers that run. Does
  /// nothing signed out, with backup off, or with no folder added.
  Future<void> run() => _current ??= _runOnce().whenComplete(() {
    _current = null;
    notifyListeners();
  });

  /// Stops the run that is going before its next request. What was sent
  /// stays, and the next run carries on.
  void stop() {
    if (_current != null) _stopRequested = true;
  }

  /// Agrees to the copy in [ComputerBackupStatus.estimate] and starts it.
  Future<void> confirmCopy() async {
    final agreed = _status.estimate?.folders;
    if (agreed == null) return;
    await _confirm(agreed);
    await run();
  }

  /// Goes back to not copying after the person turned an estimate or a
  /// question down.
  void decline() {
    if (_status.isBusy) return;
    _status = ComputerBackupStatus(lastRun: _status.lastRun);
    notifyListeners();
  }

  /// Says the folder the Quark already has under this computer's name is
  /// this computer's, as after a reinstall, and goes on with the run.
  Future<void> useExistingFolder() async {
    final account = _account();
    if (account == null) return;
    // Whatever the record says is about another folder. The Quark recognizes
    // each file it already holds here.
    await _ledger?.forget(_settings.serial ?? '');
    await _save(_settings.copyWith(claimed: _claim(account)));
    await run();
  }

  /// Backs everything up again after the computer's folder disappeared from
  /// the Quark: a run that counts first, like the very first one.
  Future<void> backUpAgain() async {
    await _ledger?.forget(_settings.serial ?? '');
    await _save(_settings.copyWith(folders: _unconfirmed()));
    await run();
  }

  List<ComputerBackupFolder> _unconfirmed() => [
    for (final folder in _settings.folders) folder.withConfirmed(false),
  ];

  Future<void> _confirm(Set<String> paths) => _save(
    _settings.copyWith(
      folders: [
        for (final folder in _settings.folders)
          paths.contains(folder.path) ? folder.withConfirmed(true) : folder,
      ],
    ),
  );

  /// `<home>/Computer backup`, relative to the Quark's files.
  static String _parent(PhoneBackupAccount account) =>
      toRootDir('${account.home}/${ComputerBackupConfig.folderName}');

  static String _root(PhoneBackupAccount account, String computerName) =>
      '${_parent(account)}/$computerName';

  String _claim(PhoneBackupAccount account) => ComputerBackupSettings.claimOf(
    _settings.serial ?? '',
    _root(account, _settings.computerName),
  );

  /// Whether the Quark has something at [path]. Throws when it does not say.
  Future<bool> _isOnQuark(String path, String serial) async {
    try {
      await _stat(path, serial: serialOrNull(serial));
      return true;
    } on FilesRequestException catch (e) {
      if (e.statusCode == 404) return false;
      rethrow;
    }
  }

  /// Adds `Computer backup` to the folders Photos leaves out, so downloads
  /// do not join the photo library. Once per device: a person who takes the
  /// entry out again is not overruled. An account that lists the only
  /// folders Photos shows needs no entry.
  Future<void> _leaveOutOfPhotos(PhoneBackupAccount account) async {
    final serial = _settings.serial ?? '';
    if (_settings.leftOutOfPhotos.contains(serial)) return;
    final rule = PhotoFolderRule(serial: serial, path: _parent(account));
    final current = await _getPhotoFolders();
    if (!_isOpen(account)) return;
    if (current.mode == PhotoFolderMode.exclude &&
        !current.folders.contains(rule)) {
      await _setPhotoFolders(
        current.copyWith(folders: [...current.folders, rule]),
      );
      if (!_isOpen(account)) return;
    }
    await _save(
      _settings.copyWith(
        leftOutOfPhotos: {..._settings.leftOutOfPhotos, serial},
      ),
    );
  }

  Future<void> _runOnce() async {
    final account = _account();
    if (account == null || !_isSupported()) return;
    _stopRequested = false;
    try {
      await _open(account);
      if (!_isOpen(account) ||
          !_settings.enabled ||
          _settings.folders.isEmpty) {
        return;
      }
      await _run(account);
    } catch (e) {
      // The record holds everything that landed, and the next run carries on
      // from there.
      debugPrint('[computer_backup_controller.dart] Run stopped: $e');
      if (_isOpen(account)) _show(ComputerBackupPhase.interrupted);
    }
  }

  /// Shows [phase], keeping the counts.
  void _show(ComputerBackupPhase phase, {ComputerBackupEstimate? estimate}) {
    _status = ComputerBackupStatus(
      phase: phase,
      total: _status.total,
      backedUp: _status.backedUp,
      estimate: estimate,
      lastRun: _ledger?.lastRun,
    );
    notifyListeners();
  }

  void _count({required int total, required int backedUp}) {
    _status = ComputerBackupStatus(
      phase: ComputerBackupPhase.running,
      total: total,
      backedUp: backedUp,
      lastRun: _status.lastRun,
    );
    notifyListeners();
  }

  Future<void> _run(PhoneBackupAccount account) async {
    final ledger = _ledger!;
    final serial = _settings.serial ?? '';
    final root = _root(account, _settings.computerName);
    _status = ComputerBackupStatus(
      phase: ComputerBackupPhase.counting,
      lastRun: ledger.lastRun,
    );
    notifyListeners();

    final device = await _device(serial);
    if (!_isOpen(account)) return;
    // Built-in storage is always there, listed or not.
    if (device == null && serial.isNotEmpty) {
      return _show(ComputerBackupPhase.needsDevice);
    }
    final onQuark = await _isOnQuark(root, serial);
    if (!_isOpen(account)) return;
    if (onQuark && _settings.claimed != _claim(account)) {
      return _show(ComputerBackupPhase.nameTaken);
    }
    if (!onQuark && ledger.all.any((entry) => entry.serial == serial)) {
      return _show(ComputerBackupPhase.copyMissing);
    }
    try {
      await _leaveOutOfPhotos(account);
    } on ApiException catch (e) {
      // The Quark answered and said no, as to a list that is full. That is
      // no reason to leave the files without a copy.
      debugPrint('[computer_backup_controller.dart] Photos not told: $e');
    }
    if (!_isOpen(account)) return;

    final run = _Run(
      account: account,
      serial: serial,
      root: root,
      ledger: ledger,
      uploader: VerifiedUploader(
        client: _client,
        sessions: _sessions!..pruneStale(now: _now()),
        now: _now,
        chunkSizeBytes: _chunkSizeBytes,
        chunkRetryBackoff: _chunkRetryBackoff,
      ),
      freeBytes: _freeBytes(device),
      reserveBytes: ComputerBackupConfig.reserveFor(device?.totalBytes ?? 0),
      folderNames: {
        for (final folder in _settings.folders) folder.path: folder.name,
      },
    );
    final scan = await _files.scan([
      for (final folder in _settings.folders) folder.path,
    ], maxFiles: _maxFiles);
    if (!_isOpen(account)) return;
    _scanned = {for (final folder in scan.folders) folder.path: folder};
    run.skips = scan.skips;
    final pending = [
      for (final file in scan.files)
        if (!(_known(run, file)?.matches(file) ?? false)) file,
    ];
    if (_shouldStop(run)) return _show(ComputerBackupPhase.stopped);

    final read = {
      for (final folder in scan.folders)
        if (folder.state == ComputerFolderState.read) folder.path,
    };
    final unconfirmed = {
      for (final folder in _settings.folders)
        if (!folder.confirmed) folder.path,
    };
    if (pending.any((file) => unconfirmed.contains(file.folder))) {
      final bytes = pending.fold(0, (sum, file) => sum + file.size);
      final free = run.freeBytes;
      return _show(
        ComputerBackupPhase.confirmCopy,
        estimate: ComputerBackupEstimate(
          files: pending.length,
          bytes: bytes,
          folders: read,
          freeBytes: free,
          fits: free == null || free - bytes >= run.reserveBytes,
        ),
      );
    }
    // From here on the folder on the Quark is this computer's, even if the
    // app is closed before the first file is recorded.
    if (_settings.claimed != _claim(account)) {
      await _save(_settings.copyWith(claimed: _claim(account)));
    }
    await _confirm(read);

    _count(
      total: scan.files.length,
      backedUp: scan.files.length - pending.length,
    );
    await _followMoves(run, scan, pending);
    var next = 0;
    Future<void> worker() async {
      while (next < pending.length && !run.full && !_shouldStop(run)) {
        await _backUp(run, pending[next++]);
      }
    }

    await Future.wait([
      for (var i = 0; i < ComputerBackupConfig.maxConcurrentUploads; i++)
        worker(),
    ]);
    await _dateOlder(run, scan.files);
    await _end(run);
  }

  /// Ends [run]: keeps how it went, and shows it.
  Future<void> _end(_Run run) async {
    if (!_isOpen(run.account)) return;
    final phase = run.full
        ? ComputerBackupPhase.quarkFull
        : _stopRequested || !_settings.enabled
        ? ComputerBackupPhase.stopped
        : run.unreachable
        ? ComputerBackupPhase.interrupted
        : ComputerBackupPhase.finished;
    await run.ledger.recordRun(
      ComputerBackupRun(
        at: _now(),
        finished: phase == ComputerBackupPhase.finished,
        total: _status.total,
        backedUp: _status.backedUp,
        counts: run.skips.counts,
        listed: run.skips.listed,
      ),
    );
    if (_isOpen(run.account)) _show(phase);
  }

  /// The device with this [serial], when it is connected and enabled.
  Future<StorageDevice?> _device(String serial) async => (await _listDevices())
      .where((device) => device.serial == serial && device.isEnabled)
      .firstOrNull;

  /// The free space the Quark reports for [device], null when it does not
  /// say. Nothing guards the drive then: a Quark that cannot tell would
  /// otherwise never be backed up to.
  static int? _freeBytes(StorageDevice? device) =>
      device == null || device.totalBytes <= 0 ? null : device.availableBytes;

  /// Whether [run] should send no more.
  bool _shouldStop(_Run run) =>
      isDisposed ||
      _stopRequested ||
      run.stopped ||
      !_settings.enabled ||
      !_isOpen(run.account);

  /// Moves the Quark's copy of each file that was renamed or moved on the
  /// computer, and takes it out of [pending], so tidying a folder does not
  /// send everything in it again.
  ///
  /// A recorded file counts as renamed only when its folder was read to the
  /// end without it, the computer has nothing at its old place, and it is the
  /// only such file with that content, as the new one is. Anything less
  /// certain is sent as a new file.
  Future<void> _followMoves(
    _Run run,
    ComputerBackupScan scan,
    List<ComputerFile> pending,
  ) async {
    final found = {for (final folder in scan.folders) folder.path: <String>{}};
    for (final file in scan.files) {
      found[file.folder]?.add(file.relativePath);
    }
    final folders = {for (final folder in scan.folders) folder.path: folder};
    final gone = <int, List<ComputerBackupEntry>>{};
    for (final entry in run.ledger.all) {
      if (entry.serial == run.serial &&
          (folders[entry.folder]?.provesGone(entry.relativePath) ?? false) &&
          !found[entry.folder]!.contains(entry.relativePath)) {
        (gone[entry.size] ??= []).add(entry);
      }
    }
    if (gone.isEmpty) return;

    final arrived = <String, List<ComputerFile>>{};
    for (final file in pending) {
      if (!gone.containsKey(file.size) || _known(run, file) != null) {
        continue;
      }
      if (_shouldStop(run)) return;
      try {
        final hash = await _files.hash(file.path, size: file.size);
        run.hashes[file.path] = hash;
        (arrived[hash] ??= []).add(file);
      } catch (e) {
        // Sending it fails the same way, which is where it is reported.
        debugPrint('[computer_backup_controller.dart] Cannot read: $e');
      }
    }
    final goneByHash = <String, List<ComputerBackupEntry>>{};
    for (final entry in gone.values.expand((entries) => entries)) {
      (goneByHash[entry.sha256] ??= []).add(entry);
    }
    final moved = <String>{};
    for (final MapEntry(key: hash, value: files) in arrived.entries) {
      if (_shouldStop(run)) break;
      if ((files, goneByHash[hash]) case ([final file], [final entry])) {
        if (await _followMove(run, entry, file)) moved.add(file.path);
      }
    }
    pending.removeWhere((file) => moved.contains(file.path));
  }

  /// Moves the Quark's copy of [entry] to where [file] belongs. False when
  /// it is not certain to be the same file, or the new name is taken.
  Future<bool> _followMove(
    _Run run,
    ComputerBackupEntry entry,
    ComputerFile file,
  ) async {
    final target =
        '${_dirFor(run, file)}/${cleanFolderName(_nameOf(file.relativePath))}';
    try {
      final before = await _files.look(
        ComputerFile(
          folder: entry.folder,
          relativePath: entry.relativePath,
          size: entry.size,
          modified: entry.modified,
        ),
      );
      if (before != null ||
          target == entry.quarkPath ||
          !await _quarkStillHolds(entry) ||
          // A move replaces what is at its target, so the name has to be
          // free.
          await _isOnQuark(target, run.serial)) {
        return false;
      }
      if (_shouldStop(run)) return false;
      await _move(
        entry.quarkPath,
        target,
        oldDeviceSerial: run.serial,
        newDeviceSerial: run.serial,
      );
    } catch (e) {
      // Sent as a new file instead, which is where a Quark that is out of
      // reach is noticed.
      debugPrint('[computer_backup_controller.dart] Not moved: $e');
      return false;
    }
    await run.ledger.recordMove(
      entry,
      entry.copyWith(
        folder: file.folder,
        relativePath: file.relativePath,
        modified: file.modified,
        quarkPath: target,
        dated: entry.dated && entry.modified == file.modified,
      ),
    );
    _advance(run);
    return true;
  }

  /// Whether the Quark's copy of [entry] still has the bytes this computer
  /// sent. The Quark compares them itself: offered the same bytes under the
  /// same name, it answers that it has the file already.
  Future<bool> _quarkStillHolds(ComputerBackupEntry entry) async {
    final slash = entry.quarkPath.lastIndexOf('/');
    try {
      final session = await _client.createSession(
        rootDir: entry.quarkPath.substring(0, slash),
        fileName: entry.quarkPath.substring(slash + 1),
        totalSize: entry.size,
        serial: serialOrNull(entry.serial),
        sha256: entry.sha256,
      );
      if (session.existing) return session.path == entry.quarkPath;
      // The name is free, so the copy is gone from there.
      await _client.deleteSession(session.sessionId);
      return false;
    } on ApiException catch (e) {
      if (e.statusCode == 409) return false;
      rethrow;
    }
  }

  /// What the record says of [file] on the device [run] sends to. A copy on
  /// another device is not a copy here.
  static ComputerBackupEntry? _known(_Run run, ComputerFile file) {
    final entry = run.ledger.entry(file.folder, file.relativePath);
    return entry?.serial == run.serial ? entry : null;
  }

  static String _nameOf(String relativePath) =>
      relativePath.substring(relativePath.lastIndexOf('/') + 1);

  /// The folder on the Quark [file] goes to, laid out as on the computer.
  static String _dirFor(_Run run, ComputerFile file) => [
    run.root,
    run.folderNames[file.folder]!,
    for (final name in file.relativePath.split('/')..removeLast())
      cleanFolderName(name),
  ].join('/');

  void _advance(_Run run) {
    run.unreachableInARow = 0;
    if (!_isOpen(run.account)) return;
    _count(total: _status.total, backedUp: _status.backedUp + 1);
  }

  /// Hashes [file], sends it unless it only looks changed, and records it.
  Future<void> _backUp(_Run run, ComputerFile file) async {
    // Removed from the backup since the scan.
    if (!_settings.folders.any((folder) => folder.path == file.folder)) return;
    final known = _known(run, file);
    try {
      final String hash;
      try {
        hash =
            run.hashes.remove(file.path) ??
            await _files.hash(file.path, size: file.size);
      } catch (e) {
        debugPrint('[computer_backup_controller.dart] Cannot read: $e');
        throw const UploadFailed(UploadFailure.unreadable);
      }
      if (_shouldStop(run)) return;
      if (known != null && known.sha256 == hash) {
        // Touched, not changed.
        await run.ledger.record(known.copyWith(modified: file.modified));
        return _advance(run);
      }
      if (!await _hasRoom(run, file.size)) return;
      final String path;
      try {
        path = await _send(run, file, hash);
      } finally {
        run.sending -= file.size;
      }
      final entry = ComputerBackupEntry(
        folder: file.folder,
        relativePath: file.relativePath,
        size: file.size,
        modified: file.modified,
        sha256: hash,
        quarkPath: path,
        serial: run.serial,
      );
      // One write for each file. If the app is closed before it, the Quark
      // recognizes the file when it is offered again.
      await run.ledger.record(await _date(run, entry));
      _advance(run);
    } on UploadInterrupted catch (e) {
      debugPrint('[computer_backup_controller.dart] Left for later: $e');
      if (_shouldStop(run)) return;
      run.unreachable = true;
      run.unreachableInARow++;
      if (e.fatal ||
          run.unreachableInARow >=
              ComputerBackupConfig.maxConsecutiveUnreachable) {
        run.stopped = true;
      }
    } on UploadFailed catch (e) {
      run.unreachableInARow = 0;
      final now = await _files.look(file);
      // Deleted or renamed since the scan. The next one sees it as it is.
      if (now == null) return;
      final changed = now.size != file.size || now.modified != file.modified;
      run.skips.add(
        file.path,
        changed
            ? ComputerBackupSkip.changed
            : switch (e.reason) {
                UploadFailure.unreadable => ComputerBackupSkip.unreadable,
                UploadFailure.canceled => ComputerBackupSkip.canceled,
                UploadFailure.mismatch ||
                UploadFailure.refused => ComputerBackupSkip.refused,
              },
        limit: ComputerBackupConfig.maxListedSkips,
      );
    }
  }

  /// Sends [file], whose hash is [hash], and answers where it landed. One
  /// that arrives damaged is sent once more.
  Future<String> _send(_Run run, ComputerFile file, String hash) async {
    for (var attempt = 1; ; attempt++) {
      final source = await _files.open(file.path);
      if (source == null) throw const UploadFailed(UploadFailure.unreadable);
      try {
        if (source.size != file.size) {
          throw const UploadFailed(UploadFailure.mismatch);
        }
        return await run.uploader.send(
          source: source,
          rootDir: _dirFor(run, file),
          fileName: _nameOf(file.relativePath),
          sha256: hash,
          serial: serialOrNull(run.serial),
          shouldStop: () => _shouldStop(run),
        );
      } on UploadFailed catch (e) {
        if (e.reason != UploadFailure.mismatch ||
            source.size != file.size ||
            attempt > 1) {
          rethrow;
        }
      } finally {
        source.release();
      }
    }
  }

  /// Whether the Quark's drive can take [size] more bytes and keep the room
  /// a run always leaves. Ends [run] when it can't.
  Future<bool> _hasRoom(_Run run, int size) async {
    bool isShort() => switch (run.freeBytes) {
      final free? => free - size < run.reserveBytes,
      null => false,
    };
    // Files the Quark already held took none of the room counted for them,
    // so it is asked before the run stops too.
    if (run.sinceFreeCheck >= ComputerBackupConfig.freeSpaceCheckBytes ||
        (run.sinceFreeCheck > 0 && isShort())) {
      run.sinceFreeCheck = 0;
      try {
        // What is on its way has not all arrived, so the Quark may not count
        // it yet.
        if (_freeBytes(await _device(run.serial)) case final free?) {
          run.freeBytes = free - run.sending;
        }
      } catch (e) {
        // The count kept here still holds.
        debugPrint('[computer_backup_controller.dart] No free space: $e');
      }
    }
    if (isShort()) {
      run.full = true;
      return false;
    }
    // Taken off now, so that two uploads at once don't count on the same
    // room.
    if (run.freeBytes case final free?) run.freeBytes = free - size;
    run.sending += size;
    run.sinceFreeCheck += size;
    return true;
  }

  /// Gives the Quark's copy of [entry] the file's own modified date, and
  /// answers the entry marked as dated. The entry as it was when the Quark
  /// could not be reached: the next run tries again.
  Future<ComputerBackupEntry> _date(_Run run, ComputerBackupEntry entry) async {
    if (run.datingStopped) return entry;
    try {
      await _setModifiedTime(
        entry.quarkPath,
        serial: serialOrNull(entry.serial),
        modifiedAt: DateTime.fromMicrosecondsSinceEpoch(entry.modified),
      );
    } on ApiException catch (e) {
      // A date the Quark won't take, or a file that has gone, stays so.
      if (const {400, 403, 404}.contains(e.statusCode)) {
        return entry.copyWith(dated: true);
      }
      debugPrint('[computer_backup_controller.dart] Dating stopped: $e');
      run.datingStopped = true;
      return entry;
    } catch (e) {
      debugPrint('[computer_backup_controller.dart] Dating stopped: $e');
      run.datingStopped = true;
      return entry;
    }
    return entry.copyWith(dated: true);
  }

  /// Dates the copies of [files] an earlier run could not.
  Future<void> _dateOlder(_Run run, List<ComputerFile> files) async {
    for (final file in files) {
      final entry = _known(run, file);
      if (entry == null || entry.dated) continue;
      if (_shouldStop(run) || run.datingStopped) return;
      final dated = await _date(run, entry);
      if (dated.dated) await run.ledger.record(dated);
    }
  }
}

/// What one run works with, and how it is going.
class _Run {
  _Run({
    required this.account,
    required this.serial,
    required this.root,
    required this.ledger,
    required this.uploader,
    required this.freeBytes,
    required this.reserveBytes,
    required this.folderNames,
  });

  final PhoneBackupAccount account;
  final String serial;

  /// The computer's folder on the Quark.
  final String root;
  final ComputerBackupLedger ledger;
  final VerifiedUploader uploader;

  /// The Quark's free space, less what this run sent since it last asked.
  /// Null when the Quark does not say.
  int? freeBytes;

  /// The free space the run leaves.
  final int reserveBytes;

  /// The size of the files being sent right now.
  int sending = 0;

  /// How many bytes went since the Quark was last asked for its free space.
  int sinceFreeCheck = 0;

  /// Each added folder's name on the Quark, by its path.
  final Map<String, String> folderNames;

  /// Hashes read while looking for renamed files, by path.
  final Map<String, String> hashes = {};

  /// What was not copied.
  ComputerBackupSkips skips = ComputerBackupSkips();

  /// Whether the Quark failed to answer at some point, and how many files in
  /// a row did not get through.
  bool unreachable = false;
  int unreachableInARow = 0;

  /// Set when the Quark's drive has no more room to give. No other file is
  /// started, and the one being sent, which has its room, still finishes.
  bool full = false;

  /// Set once the run should send no more.
  bool stopped = false;

  /// Set once the Quark showed it can't date files now.
  bool datingStopped = false;
}
