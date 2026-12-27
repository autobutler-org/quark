import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart'
    show PhoneBackupAccount, PhoneBackupController, PhoneBackupDevicePicker;
import 'package:quark/models/computer_backup.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/models/known_file.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/backup_device_identity.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/services/computer_backup_ledger.dart';
import 'package:quark/services/computer_backup_prefs.dart';
import 'package:quark/services/computer_backup_service.dart';
import 'package:quark/services/computer_conditions.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/known_files_service.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/verified_uploader.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_rules.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart' hide isWithin;
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/upload_config.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark_widgets/quark_widgets.dart' show ConnectionMode;

/// Backs up the folders a person chooses on their computer to the Quark
/// (#5574, #5575), and holds the settings for it.
/// `docs/design/computer-backup.md` is the design.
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
/// A changed file replaces the copy this computer sent before, which the
/// Quark keeps as an earlier version. A copy that was edited or deleted on the
/// Quark is left alone, and the file lands beside it. A file whose bytes are
/// already somewhere in the account's own home is recorded, not sent.
///
/// It does nothing until it is told to: [run] is the person's **Back up
/// now**, and [runAutomatic] is `ComputerBackupScheduler`'s. An automatic run
/// waits on a metered network and a low battery, skips a folder nobody agreed
/// to yet, and never answers a question for the person.
///
/// Every service call is a constructor parameter, so a test passes fakes.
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
    Future<Map<String, KnownFile>> Function(Iterable<String> hashes)
        knownFiles =
        KnownFilesService.knownFiles,
    ComputerConditions? conditions,
    bool Function() isOffline = _appIsOffline,
    Future<ComputerBackupLedger> Function(String accountKey) openLedger =
        openComputerBackupLedger,
    Future<UploadSessionStore> Function(String accountKey) openSessions =
        ComputerBackupPrefs.openSessions,
    Future<ComputerBackupSettings> Function(String accountKey) loadSettings =
        ComputerBackupPrefs.loadSettings,
    Future<void> Function(String accountKey, ComputerBackupSettings settings)
        saveSettings =
        ComputerBackupPrefs.saveSettings,
    Future<void> Function(String id, ComputerBackupReport report) sendReport =
        ComputerBackupService.report,
    Future<String> Function() deviceId = BackupDeviceIdentity.id,
    PhoneBackupAccount? Function() account =
        PhoneBackupController.signedInAccount,
    bool Function()? isAdmin,
    bool Function() isSupported = runsOnComputer,
    DateTime Function() now = DateTime.now,
    int maxFiles = ComputerBackupConfig.maxFiles,
    int maxVersionedBytes = ComputerBackupConfig.maxVersionedBytes,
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
       _knownFiles = knownFiles,
       _conditions = conditions ?? ComputerConditions.instance,
       _isOffline = isOffline,
       _openLedger = openLedger,
       _openSessions = openSessions,
       _loadSettings = loadSettings,
       _saveSettings = saveSettings,
       _sendReport = sendReport,
       _deviceId = deviceId,
       _account = account,
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _isSupported = isSupported,
       _now = now,
       _maxFiles = maxFiles,
       _maxVersionedBytes = maxVersionedBytes,
       _chunkSizeBytes = chunkSizeBytes,
       _chunkRetryBackoff = chunkRetryBackoff;

  /// The app's one controller, so a run goes on when Settings is closed.
  static final ComputerBackupController instance = ComputerBackupController();

  /// Whether this is a desktop app, which can read the person's folders.
  static bool runsOnComputer() =>
      !kIsWeb &&
      const {
        TargetPlatform.linux,
        TargetPlatform.macOS,
        TargetPlatform.windows,
      }.contains(defaultTargetPlatform);

  static bool _appIsOffline() =>
      ConnectionController.instance.mode == ConnectionMode.offline;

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
  final Future<Map<String, KnownFile>> Function(Iterable<String> hashes)
  _knownFiles;
  final ComputerConditions _conditions;
  final bool Function() _isOffline;
  final Future<ComputerBackupLedger> Function(String accountKey) _openLedger;
  final Future<UploadSessionStore> Function(String accountKey) _openSessions;
  final Future<ComputerBackupSettings> Function(String accountKey)
  _loadSettings;
  final Future<void> Function(
    String accountKey,
    ComputerBackupSettings settings,
  )
  _saveSettings;
  final Future<void> Function(String id, ComputerBackupReport report)
  _sendReport;
  final Future<String> Function() _deviceId;
  final PhoneBackupAccount? Function() _account;
  final bool Function() _isAdmin;
  final bool Function() _isSupported;
  final DateTime Function() _now;
  final int _maxFiles;
  final int _maxVersionedBytes;
  final int _chunkSizeBytes;
  final Duration _chunkRetryBackoff;

  ComputerBackupSettings _settings = const ComputerBackupSettings();
  ComputerBackupStatus _status = const ComputerBackupStatus();
  Map<ComputerFolderShortcut, String> _shortcuts = const {};
  String? _deviceName;
  int _timesChosenAgain = 0;

  /// What the last scan said about each added folder, by path.
  Map<String, ComputerFolderScan> _scanned = const {};

  /// The account whose settings and record are open, and those.
  String? _openKey;
  Future<void>? _opening;
  ComputerBackupLedger? _ledger;
  UploadSessionStore? _sessions;

  /// What the folders hold and what of it is not on the Quark yet, null
  /// until a run has read them all.
  _Inventory? _inventory;

  Future<void>? _current;
  bool _isAutomatic = false;
  Future<void>? _queued;
  Set<String>? _queuedPaths;
  bool _stopRequested = false;

  /// Set when the person chose Stop, until they choose Back up now.
  bool _heldByPerson = false;

  /// Set when the person agreed to use a metered network, until that backup
  /// is over.
  bool _meteredAgreed = false;

  /// The files that wait their turn, and when it comes.
  Map<String, DateTime> _waiting = const {};

  /// The files over the limit on separate copies that were read since they
  /// last changed, with the time they had. They are not read again.
  final Map<String, int> _overLimit = {};

  /// Whether the computer's whole folder was gone from the Quark when a run
  /// last looked.
  bool _isCopyMissing = false;

  /// What [report] answers, and what the Quark was last told and when.
  ComputerBackupReport? _report;
  (String, DateTime)? _told;
  Future<void> _telling = Future<void>.value();

  /// Where this computer's backup stands, in the counts the Quark is told
  /// (#5579). Null until backup is on for the signed-in account, or has been.
  ComputerBackupReport? get report => _report;

  /// The time by the clock [report] goes by.
  DateTime get now => _now();

  /// Whether [report] comes from looking through the folders, rather than
  /// from what the last run found before the app was started.
  bool get hasLooked => _inventory != null;

  /// The files that were backed up and then deleted on the Quark, by path.
  /// They are not sent again unless they change or the person asks.
  Set<String> get deletedOnQuark => _inventory?.deleted ?? const {};

  /// The files that were not copied, by name, each with why.
  List<ComputerBackupSkipped> get notCopied =>
      _inventory?.skips.listed() ?? _ledger?.lastRun?.listed ?? const [];

  /// Names the Quark and account whose settings are open, null before one is.
  String? get accountKey => _openKey;

  /// Whether the signed-in account's settings have been read.
  bool get isLoaded => _ledger != null;

  /// Whether a run is going, also one [status] says nothing about.
  bool get isRunning => _current != null;

  /// Completes when the run that is going is over, at once when none is.
  Future<void> get whenIdle => _current ?? Future.value();

  /// The files that are waiting until they have been left alone for a while,
  /// by path, and when each may be sent.
  Map<String, DateTime> get waiting => _waiting;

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

  /// How often a folder was chosen again, which opened one that was shut.
  int get timesChosenAgain => _timesChosenAgain;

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
    _inventory = null;
    _waiting = const {};
    _overLimit.clear();
    _heldByPerson = false;
    _meteredAgreed = false;
    _isCopyMissing = false;
    _report = null;
    _told = null;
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
        _report = _makeReport();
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
    _report = _makeReport();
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
      _requestStop();
      await _save(_settings.copyWith(enabled: false));
      return _tellQuark();
    }
    final account = _account();
    if (account == null) return;
    await _open(account);
    _heldByPerson = false;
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

  /// Makes Quark keep running with its window closed, or no longer (#5578).
  Future<void> setKeepRunning(bool keepRunning) =>
      _save(_settings.copyWith(keepRunning: keepRunning));

  /// Asks [pick] which storage device the backup goes to. What is on the old
  /// one stays there, and the next run copies everything to the new one,
  /// after saying how much that is: the old one may be broken or gone. Throws
  /// when the devices cannot be listed.
  Future<void> chooseDevice({required PhoneBackupDevicePicker pick}) async {
    if (_status.isBusy || !_isAdmin()) return;
    final serial = await _resolveSerial(pick: pick, chooseDevice: true);
    if (serial == null || serial == _settings.serial) return;
    await _interruptAutomatic();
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

  /// Asks the person for the added folder at [path] once more, after the system
  /// stopped letting Quark open it (#5683). Answers why the folder they chose
  /// won't do, or null when it did or they canceled.
  Future<ComputerFolderRefusal?> chooseFolderAgain(String path) async {
    final chosen = await _files.chooseFolder(startIn: path);
    if (chosen == null || chosen.isEmpty) return null;
    final (path: real, :refusal) = await _files.checkFolder(
      chosen,
      added: const [],
    );
    if (real == null) return refusal;
    if (real != path) return ComputerFolderRefusal.notTheSame;
    _scanned = {..._scanned}..remove(path);
    _timesChosenAgain++;
    _report = _makeReport();
    notifyListeners();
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
    _inventory?.removeFolder(path);
    _report = _makeReport();
    decline();
    _tellQuark();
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
    await _interruptAutomatic();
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
    _tellQuark();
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
  /// question for the person. While a run the person started is going,
  /// answers that run; one that started by itself is finished first. Does
  /// nothing signed out, with backup off, or with no folder added.
  Future<void> run() => _runAsked();

  Future<void> _runAsked({Set<String>? only}) {
    _heldByPerson = false;
    final current = _current;
    if (current == null) return _start(automatic: false, only: only);
    if (!_isAutomatic && only == null) return current;
    // The run that is going may be past the files in [only].
    // Everything, once asked for, is not narrowed by a Retry.
    _queuedPaths = _queued == null
        ? only
        : only == null || _queuedPaths == null
        ? null
        : {..._queuedPaths!, ...only};
    return _queued ??= current.then((_) {
      _queued = null;
      return _runAsked(only: _queuedPaths);
    });
  }

  /// A run nobody asked for: everything in the folders the person has agreed
  /// to, or just the files at [changed] and what is inside the folders there.
  /// Answers how it ended, or null when there was nothing to do. While another
  /// run is going, answers null at once.
  Future<ComputerBackupPhase?> runAutomatic({Set<String>? changed}) async {
    if (_current != null) return null;
    _lastEnd = null;
    await _start(automatic: true, only: changed);
    return _lastEnd;
  }

  ComputerBackupPhase? _lastEnd;

  Future<void> _start({required bool automatic, Set<String>? only}) {
    _isAutomatic = automatic;
    return _current = _runOnce(only).whenComplete(() {
      _current = null;
      _isAutomatic = false;
      if (!_status.isAsking) _meteredAgreed = false;
      notifyListeners();
    });
  }

  /// Sends the files at [paths] again, also ones that changed too often or
  /// were sent a short while ago.
  Future<void> retry(Iterable<String> paths) async {
    final ledger = _ledger;
    if (ledger == null) return;
    final only = <String>{};
    for (final path in paths) {
      final (folder, inside) = _locate(path) ?? ('', '');
      if (folder.isEmpty) continue;
      only.add(path);
      _overLimit.remove(path);
      final entry = ledger.entry(folder, inside);
      if (entry != null && (entry.copies.isNotEmpty || entry.sentAt != null)) {
        await ledger.record(entry.afresh());
      }
    }
    if (only.isNotEmpty) await _runAsked(only: only);
  }

  /// Sends the files at [paths] as new ones, though their copies were deleted
  /// on the Quark.
  Future<void> backUpDeleted(Iterable<String> paths) async {
    final ledger = _ledger;
    if (ledger == null) return;
    await _interruptAutomatic();
    final only = <String>{};
    for (final path in paths) {
      if (!deletedOnQuark.contains(path)) continue;
      final (folder, inside) = _locate(path) ?? ('', '');
      final entry = ledger.entry(folder, inside);
      if (entry != null) await ledger.recordRemoved(entry);
      _inventory
        ?..deleted.remove(path)
        ..left.add(path);
      only.add(path);
    }
    if (only.isNotEmpty) await _runAsked(only: only);
  }

  /// The added folder [path] is in, and where in it.
  (String folder, String inside)? _locate(String path) {
    for (final folder in _settings.folders) {
      if (path == folder.path) return (folder.path, '');
      if (isWithin(path, folder.path)) {
        return (folder.path, path.substring(folder.path.length + 1));
      }
    }
    return null;
  }

  /// Stops the run that is going before its next request, and starts none by
  /// itself until the person chooses Back up now or the app is started again.
  /// What was sent stays, and the next run carries on.
  void stop() {
    if (_current == null) return;
    _heldByPerson = true;
    _requestStop();
  }

  void _requestStop() {
    if (_current != null) _stopRequested = true;
  }

  /// Ends a run that started by itself, before a change it must not see
  /// halfway. It starts again later.
  Future<void> _interruptAutomatic() async {
    if (!_isAutomatic) return;
    _requestStop();
    await _current;
  }

  /// Agrees to the copy in [ComputerBackupStatus.estimate] and starts it.
  Future<void> confirmCopy() async {
    final agreed = _status.estimate?.folders;
    if (agreed == null) return;
    await _confirm(agreed);
    await run();
  }

  /// Agrees to use a network that may cost money, for this one backup.
  Future<void> confirmMetered() async {
    _meteredAgreed = true;
    await run();
  }

  /// Goes back to not copying after the person turned an estimate or a
  /// question down.
  void decline() {
    if (_status.isBusy) return;
    _meteredAgreed = false;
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

  Future<void> _runOnce(Set<String>? only) async {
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
      if (_isAutomatic && !_settings.folders.any((f) => f.confirmed)) return;
      await _conditions.refresh();
      if (!_isOpen(account)) return;
      if (_mustWait case final phase?) return _show(phase);
      await _run(account, only);
    } catch (e) {
      // The record holds everything that landed, and the next run carries on
      // from there.
      debugPrint('[computer_backup_controller.dart] Run stopped: $e');
      if (_isOpen(account)) _show(ComputerBackupPhase.interrupted);
    }
  }

  /// What keeps the run that is going from sending now, null when nothing
  /// does.
  ComputerBackupPhase? get _mustWait {
    final metered = _conditions.isMetered && !_meteredAgreed;
    if (!_isAutomatic) {
      return metered ? ComputerBackupPhase.confirmMetered : null;
    }
    if (_heldByPerson) return ComputerBackupPhase.stopped;
    if (_isOffline()) return ComputerBackupPhase.interrupted;
    if (metered) return ComputerBackupPhase.waitingForNetwork;
    return _conditions.isSavingPower
        ? ComputerBackupPhase.waitingForPower
        : null;
  }

  /// Shows [status], unless a run that started by itself would take a
  /// question off the screen.
  void _publish(ComputerBackupStatus status) {
    _status = _isAutomatic && _status.isAsking
        ? _status.withLastRun(status.lastRun)
        : status;
    notifyListeners();
  }

  /// Ends the run with [phase], keeping the counts.
  void _show(ComputerBackupPhase phase, {ComputerBackupEstimate? estimate}) {
    _lastEnd = phase;
    _report = _makeReport();
    if (phase != ComputerBackupPhase.interrupted) _tellQuark();
    _publish(
      ComputerBackupStatus(
        phase: phase,
        total: _inventory?.total ?? _status.total,
        backedUp: _inventory?.backedUp ?? _status.backedUp,
        estimate: estimate,
        lastRun: _ledger?.lastRun,
      ),
    );
  }

  /// Shows how far the run is.
  void _count(_Run run) => _publish(
    ComputerBackupStatus(
      phase: ComputerBackupPhase.running,
      total: run.inventory.total,
      backedUp: run.inventory.backedUp,
      lastRun: run.ledger.lastRun,
    ),
  );

  Future<void> _run(PhoneBackupAccount account, Set<String>? changed) async {
    final ledger = _ledger!;
    final serial = _settings.serial ?? '';
    final root = _root(account, _settings.computerName);
    // One that starts by itself mostly finds nothing to do, and says nothing
    // until it does.
    if (!_isAutomatic) {
      _status = ComputerBackupStatus(
        phase: ComputerBackupPhase.counting,
        lastRun: ledger.lastRun,
      );
      notifyListeners();
    }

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
    _isCopyMissing =
        !onQuark &&
        ledger.all.any((entry) => entry.serial == serial && !entry.elsewhere);
    if (_isCopyMissing) {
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

    final folders = [
      for (final folder in _settings.folders)
        // Nobody has agreed to copying an unconfirmed one.
        if (folder.confirmed || !_isAutomatic) folder.path,
    ];
    // Without a full look at the folders first there is nothing to add to.
    final only = _inventory == null ? null : _byFolder(changed, folders);
    final scan = await _files.scan(folders, maxFiles: _maxFiles, only: only);
    if (!_isOpen(account)) return;
    final inventory = only == null
        ? _inventory = _Inventory(scan, before: _inventory)
        : (_inventory!..update(scan, only, maxFiles: _maxFiles));
    _scanned = {
      ..._scanned,
      for (final folder in inventory.folders.values) folder.path: folder,
    };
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
      inventory: inventory,
      waiting: only == null
          ? {}
          : {
              for (final MapEntry(key: path, value: due) in _waiting.entries)
                if (!changed!.any((other) => isWithin(path, other))) path: due,
            },
    );
    final found = only == null
        ? scan.files
        : [
            for (final file in scan.files)
              if (inventory.holds(file)) file,
          ];
    await _checkElsewhere(run, found);
    final pending = [
      for (final file in found)
        if (run.lost.contains(file.path) ||
            !(_known(run, file)?.matches(file) ?? false))
          file,
    ];
    for (final file in pending) {
      inventory.left.add(file.path);
      inventory.deleted.remove(file.path);
    }
    if (_shouldStop(run)) return _end(run);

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
          folders: _readFolders(scan),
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
    if (unconfirmed.isNotEmpty && !_isAutomatic) {
      await _confirm(_readFolders(scan));
    }

    pending.removeWhere((file) => _putOff(run, file));
    if (pending.isNotEmpty) {
      _count(run);
      await _followMoves(run, scan, pending, isWhole: only == null);
    }
    var next = 0;
    Future<void> worker() async {
      while (next < pending.length && !run.full && !_shouldStop(run)) {
        final file = next++;
        await _prepare(run, pending, file);
        if (!_shouldStop(run)) await _backUp(run, pending[file]);
      }
    }

    await Future.wait([
      for (var i = 0; i < ComputerBackupConfig.maxConcurrentUploads; i++)
        worker(),
    ]);
    await _dateOlder(run, found);
    if (only == null) {
      inventory.isComplete = !run.stopped && !run.full;
      await _checkDeleted(run, found);
    }
    await _end(run);
  }

  static Set<String> _readFolders(ComputerBackupScan scan) => {
    for (final folder in scan.folders)
      if (folder.state == ComputerFolderState.read) folder.path,
  };

  /// [changed] by the one of [folders] each path is in, relative to it. Null
  /// for null, which is everything.
  Map<String, Set<String>>? _byFolder(
    Set<String>? changed,
    List<String> folders,
  ) {
    if (changed == null) return null;
    final only = <String, Set<String>>{};
    for (final path in changed) {
      if (_locate(path) case (
        final folder,
        final inside,
      ) when folders.contains(folder)) {
        (only[folder] ??= {}).add(inside);
      }
    }
    return only;
  }

  /// Whether [file] has to wait before it is sent, and if so keeps until
  /// when. Every run waits a day between two copies of a file the Quark keeps
  /// as separate copies when it is large. The other waits are only for a run
  /// that starts by itself: a file has to be left alone for a while, so that
  /// one still being written is not sent, and one that is saved all day is
  /// not sent each time.
  bool _putOff(_Run run, ComputerFile file) {
    final known = _known(run, file);
    final now = _now();
    var due = _isAutomatic
        ? DateTime.fromMicrosecondsSinceEpoch(
            file.modified,
          ).add(ComputerBackupConfig.quietTime)
        : now;
    // A clock that was set back must not hold a file for years.
    if (due.difference(now) > ComputerBackupConfig.quietTime) due = now;
    if (known case ComputerBackupEntry(:final sentAt?, elsewhere: false)) {
      final isLarge = math.max(known.size, file.size) > _maxVersionedBytes;
      final gap = isLarge || (_isAutomatic && run.serial.isNotEmpty)
          ? ComputerBackupConfig.separateCopyInterval
          : _isAutomatic
          ? ComputerBackupConfig.resendInterval
          : Duration.zero;
      final next = DateTime.fromMillisecondsSinceEpoch(sentAt).add(gap);
      if (next.isAfter(due) && next.difference(now) <= gap) due = next;
    }
    if (!due.isAfter(now)) return false;
    run.waiting[file.path] = due;
    return true;
  }

  /// Asks the Quark whether the files in [files] that were recorded as being
  /// somewhere else in the account's home are still there, and marks the ones
  /// that are not to be sent.
  Future<void> _checkElsewhere(_Run run, List<ComputerFile> files) async {
    final entries = <ComputerFile, ComputerBackupEntry>{
      for (final file in files)
        if (_known(run, file) case final entry?
            when entry.elsewhere && entry.matches(file))
          file: entry,
    };
    if (entries.isEmpty) return;
    final Map<String, KnownFile> known;
    try {
      known = await _knownFiles({
        for (final entry in entries.values) entry.sha256,
      });
    } on ApiException catch (e) {
      debugPrint('[computer_backup_controller.dart] Not checked: $e');
      return;
    }
    for (final MapEntry(key: file, value: entry) in entries.entries) {
      if (!_countsAsCopy(run, known[entry.sha256])) run.lost.add(file.path);
    }
  }

  /// Whether [match] can stand for a copy of this computer's: it has to be in
  /// the account's own home, since anyone else's folder could lose it, and on
  /// the drive the backup goes to. One inside `Computer backup` changes
  /// whenever its own file does.
  bool _countsAsCopy(_Run run, KnownFile? match) =>
      match != null &&
      match.inHome &&
      match.serial == run.serial &&
      !isWithin(match.path, _parent(run.account));

  /// Hashes the file at [index] of [pending] and the ones after it, and asks
  /// the Quark about all of them at once, unless that was done already.
  Future<void> _prepare(_Run run, List<ComputerFile> pending, int index) async {
    while (run.prepared <= index && !_shouldStop(run)) {
      await (run.preparing ??= _prepareNext(
        run,
        pending,
      ).whenComplete(() => run.preparing = null));
    }
  }

  Future<void> _prepareNext(_Run run, List<ComputerFile> pending) async {
    var bytes = 0;
    final unknown = <String>{};
    for (
      var count = 0;
      run.prepared < pending.length &&
          count < ComputerBackupConfig.maxHashedAhead &&
          (count == 0 || bytes < ComputerBackupConfig.maxHashedAheadBytes);
      count++
    ) {
      final file = pending[run.prepared++];
      bytes += file.size;
      final known = _known(run, file);
      // One that has its own copy goes on updating that.
      if (known != null && !known.elsewhere) continue;
      if (_shouldStop(run)) return;
      try {
        unknown.add(
          run.hashes[file.path] ??= await _files.hash(
            file.path,
            size: file.size,
          ),
        );
      } catch (e) {
        // Sending it fails the same way, which is where it is reported.
        debugPrint('[computer_backup_controller.dart] Cannot read: $e');
      }
    }
    if (unknown.isEmpty || run.knownStopped) return;
    try {
      run.elsewhere.addAll(await _knownFiles(unknown));
    } catch (e) {
      // Sending a file the Quark already has only costs room.
      debugPrint('[computer_backup_controller.dart] Not asked: $e');
      run.knownStopped = true;
    }
  }

  /// Ends [run]: keeps how it went, and shows it.
  Future<void> _end(_Run run) async {
    if (!_isOpen(run.account)) return;
    _waiting = run.waiting;
    final phase = run.full
        ? ComputerBackupPhase.quarkFull
        : _stopRequested || !_settings.enabled
        ? ComputerBackupPhase.stopped
        : _mustWait ??
              (run.unreachable
                  ? ComputerBackupPhase.interrupted
                  : ComputerBackupPhase.finished);
    final inventory = run.inventory;
    final now = _now();
    final finished =
        phase == ComputerBackupPhase.finished && inventory.isComplete;
    await run.ledger.recordRun(
      ComputerBackupRun(
        at: now,
        finished: finished,
        total: inventory.total,
        backedUp: inventory.backedUp,
        deleted: inventory.deleted.length,
        finishedAt: finished ? now : run.ledger.lastRun?.finishedAt,
        counts: {
          ...inventory.skips.counts,
          if (_waiting.isNotEmpty) ComputerBackupSkip.waiting: _waiting.length,
        },
        listed: inventory.skips.listed(),
      ),
    );
    if (_isOpen(run.account)) _show(phase);
  }

  /// Notes which of [files], all of which the record says are on the Quark,
  /// were deleted there, so that they are not counted as safe. Every
  /// [ComputerBackupConfig.scanInterval], and each time the person asks.
  ///
  /// A file counts as deleted when the Quark knows its content nowhere in the
  /// account's home and has nothing at its place. One that was edited or moved
  /// there is not.
  Future<void> _checkDeleted(_Run run, List<ComputerFile> files) async {
    final inventory = run.inventory;
    if (_isAutomatic &&
        inventory.deletedCheckedAt != null &&
        _now().difference(inventory.deletedCheckedAt!) <
            ComputerBackupConfig.scanInterval -
                ComputerBackupConfig.retryInterval) {
      return;
    }
    final entries = <String, ComputerBackupEntry>{
      for (final file in files)
        if (_known(run, file) case final entry?
            when !entry.elsewhere && !inventory.left.contains(file.path))
          file.path: entry,
    };
    final deleted = <String>{};
    final isThere = <String, Future<bool>>{};
    try {
      final paths = entries.keys.toList();
      for (
        var start = 0;
        start < paths.length;
        start += KnownFilesService.maxHashesPerRequest
      ) {
        if (_shouldStop(run)) return;
        final some = paths
            .skip(start)
            .take(KnownFilesService.maxHashesPerRequest)
            .toList();
        final known = await _knownFiles({
          for (final path in some) entries[path]!.sha256,
        });
        for (final path in some) {
          final entry = entries[path]!;
          final match = known[entry.sha256];
          if (match != null && match.inHome && match.serial == run.serial) {
            continue;
          }
          if (_shouldStop(run)) return;
          final place = entry.quarkPath;
          // A folder that is gone answers for everything in it.
          final folder = place.substring(0, place.lastIndexOf('/'));
          if (!await (isThere[folder] ??= _isOnQuark(folder, run.serial)) ||
              !await _isOnQuark(place, run.serial)) {
            deleted.add(path);
          }
        }
      }
    } catch (e) {
      // What the last check found still holds.
      debugPrint('[computer_backup_controller.dart] Not checked: $e');
      return;
    }
    inventory
      ..deleted = deleted
      ..deletedCheckedAt = _now();
  }

  /// [report], counted anew.
  ComputerBackupReport? _makeReport() {
    final settings = _settings;
    if (settings.computerName.isEmpty) return null;
    final inventory = _inventory;
    final last = _ledger?.lastRun;
    final counts = inventory?.skips.counts ?? last?.counts ?? const {};
    int count(ComputerBackupSkip reason) => counts[reason] ?? 0;

    var failed = 0;
    // Files that are listed as skipped, so not as left too.
    var skippedLeft = 0;
    if (inventory != null) {
      for (final path in inventory.left) {
        switch (inventory.skips.reasonOf(path)) {
          case ComputerBackupSkip.refused || ComputerBackupSkip.canceled:
            failed++;
          case ComputerBackupSkip.unreadable ||
              ComputerBackupSkip.tooOften ||
              ComputerBackupSkip.tooLarge:
            skippedLeft++;
          default:
        }
      }
    } else {
      failed =
          count(ComputerBackupSkip.refused) +
          count(ComputerBackupSkip.canceled);
    }
    final total = inventory?.total ?? last?.total ?? 0;
    var backedUp = inventory?.backedUp ?? last?.backedUp ?? 0;
    var deleted = inventory?.deleted.length ?? last?.deleted ?? 0;
    final confirmed = settings.folders.where((folder) => folder.confirmed);
    if (confirmed.isEmpty) {
      // After another drive was chosen, what the last run found is about the
      // old one.
      backedUp = deleted = 0;
    } else if (_isCopyMissing) {
      deleted += backedUp;
      backedUp = 0;
    }
    final states = [
      for (final folder in settings.folders) ?_scanned[folder.path]?.state,
    ];
    final leftOut = [
      for (final folder in settings.folders)
        _scanned[folder.path]?.leftOut ?? 0,
    ].fold(0, (sum, n) => sum + n);
    return ComputerBackupReport(
      name: settings.computerName,
      backupEnabled: settings.enabled,
      targetSerial: settings.serial ?? '',
      filesBackedUp: backedUp,
      filesLeft: math.max(0, total - backedUp - deleted - failed - skippedLeft),
      filesFailed: failed,
      filesDeletedOnQuark: deleted,
      skipped: {
        for (final MapEntry(key: reason, value: word) in _skipWords.entries)
          if (count(reason) > 0) word: count(reason),
        if (leftOut > 0) ComputerBackupSkipReason.overLimit: leftOut,
      },
      folders: settings.folders.length,
      foldersMissing: states
          .where((state) => state == ComputerFolderState.missing)
          .length,
      foldersUnreadable: states
          .where((state) => state == ComputerFolderState.unreadable)
          .length,
      // A folder nobody agreed to yet was not backed up, so neither was
      // everything.
      lastFinishedAt: confirmed.length == settings.folders.length
          ? last?.finishedAt
          : null,
    );
  }

  static const _skipWords = {
    ComputerBackupSkip.rebuildable: ComputerBackupSkipReason.toolFolders,
    ComputerBackupSkip.link: ComputerBackupSkipReason.links,
    ComputerBackupSkip.empty: ComputerBackupSkipReason.emptyFiles,
    ComputerBackupSkip.networkDrive: ComputerBackupSkipReason.networkDrives,
    ComputerBackupSkip.cloudOnly: ComputerBackupSkipReason.cloudOnly,
    ComputerBackupSkip.tooLarge: ComputerBackupSkipReason.tooLarge,
    ComputerBackupSkip.unreadable: ComputerBackupSkipReason.unreadable,
    ComputerBackupSkip.tooOften: ComputerBackupSkipReason.changesTooOften,
  };

  /// Tells the Quark where the backup stands, for the account's other devices
  /// to show. The same news as last time waits
  /// [ComputerBackupConfig.reportInterval]. A failure is left for the next
  /// run: what is on the Quark says when it was reported.
  void _tellQuark() {
    final account = _account();
    final report = _report;
    if (account == null || report == null || !_isOpen(account)) return;
    if (_conditions.isMetered && !_meteredAgreed && report.backupEnabled) {
      return;
    }
    final now = _now();
    final news = jsonEncode(report.toJson()..remove('lastFinishedAt'));
    if (_told case (final before, final at)
        when before == news &&
            now.difference(at).abs() < ComputerBackupConfig.reportInterval) {
      return;
    }
    _told = (news, now);
    _telling = _telling.then((_) async {
      if (!_isOpen(account)) return;
      try {
        await _sendReport(await _deviceId(), report);
      } catch (e) {
        debugPrint('[computer_backup_controller.dart] Not reported: $e');
        if (_isOpen(account)) _told = null;
      }
    });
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
      _mustWait != null ||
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
    List<ComputerFile> pending, {
    required bool isWhole,
  }) async {
    final gone = isWhole ? _notFound(run, scan) : await _goneNow(run, pending);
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

  /// The recorded files that [scan], which read every folder, shows are gone
  /// from the computer, by size.
  static Map<int, List<ComputerBackupEntry>> _notFound(
    _Run run,
    ComputerBackupScan scan,
  ) {
    final found = {for (final folder in scan.folders) folder.path: <String>{}};
    for (final file in scan.files) {
      found[file.folder]?.add(file.relativePath);
    }
    final folders = {for (final folder in scan.folders) folder.path: folder};
    final gone = <int, List<ComputerBackupEntry>>{};
    for (final entry in run.ledger.all) {
      if (entry.serial == run.serial &&
          !entry.elsewhere &&
          (folders[entry.folder]?.provesGone(entry.relativePath) ?? false) &&
          !found[entry.folder]!.contains(entry.relativePath)) {
        (gone[entry.size] ??= []).add(entry);
      }
    }
    return gone;
  }

  /// The recorded files that are gone from the computer and have the size of
  /// a new file in [pending], by size: all a run that looked at a few files
  /// needs to know which of those were only renamed.
  Future<Map<int, List<ComputerBackupEntry>>> _goneNow(
    _Run run,
    List<ComputerFile> pending,
  ) async {
    final sizes = {
      for (final file in pending)
        if (_known(run, file) == null) file.size,
    };
    if (sizes.isEmpty) return const {};
    final entries = [
      for (final entry in run.ledger.all)
        if (entry.serial == run.serial &&
            !entry.elsewhere &&
            sizes.contains(entry.size) &&
            run.folderNames.containsKey(entry.folder))
          entry,
    ];
    final paths = await _files.gone([
      for (final entry in entries) _asFile(entry),
    ]);
    final gone = <int, List<ComputerBackupEntry>>{};
    for (final entry in entries) {
      if (paths.contains('${entry.folder}/${entry.relativePath}')) {
        (gone[entry.size] ??= []).add(entry);
      }
    }
    return gone;
  }

  static ComputerFile _asFile(ComputerBackupEntry entry) => ComputerFile(
    folder: entry.folder,
    relativePath: entry.relativePath,
    size: entry.size,
    modified: entry.modified,
  );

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
      final before = await _files.look(_asFile(entry));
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
        copies: entry.copies.isEmpty
            ? null
            : [
                ...entry.copies.where((copy) => copy != entry.quarkPath),
                target,
              ],
      ),
    );
    _advance(run, file);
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

  void _advance(_Run run, ComputerFile file) {
    run.unreachableInARow = 0;
    run.inventory
      ..left.remove(file.path)
      ..deleted.remove(file.path)
      ..skips.removeWhere((path) => path == file.path);
    if (_isOpen(run.account)) _count(run);
  }

  /// Hashes [file], sends it unless it only looks changed, and records it.
  Future<void> _backUp(_Run run, ComputerFile file) async {
    // Removed from the backup since the scan.
    if (!_settings.folders.any((folder) => folder.path == file.folder)) return;
    final known = _known(run, file);
    try {
      if (_overLimit[file.path] == file.modified &&
          known != null &&
          (await _separateCopies(run, known)).length >=
              ComputerBackupConfig.maxSeparateCopies) {
        return run.inventory.skips.add(file.path, ComputerBackupSkip.tooOften);
      }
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
      final isLost = run.lost.contains(file.path);
      if (known != null && known.sha256 == hash && !isLost) {
        // Touched, not changed.
        await run.ledger.record(known.copyWith(modified: file.modified));
        return _advance(run, file);
      }
      final replaces = known == null || known.elsewhere ? null : known;
      if (replaces == null) {
        final match = run.elsewhere[hash];
        if (_countsAsCopy(run, match)) {
          await run.ledger.record(
            _entry(run, file, hash, match!.path, dated: true, elsewhere: true),
          );
          return _advance(run, file);
        }
      }
      // Where the Quark can't keep the old copy as a version, both stay.
      final keepsBoth =
          replaces != null &&
          (run.serial.isNotEmpty || replaces.size > _maxVersionedBytes);
      final copies = keepsBoth ? await _separateCopies(run, replaces) : null;
      if (copies != null &&
          copies.length >= ComputerBackupConfig.maxSeparateCopies) {
        _overLimit[file.path] = file.modified;
        return run.inventory.skips.add(file.path, ComputerBackupSkip.tooOften);
      }
      if (!await _hasRoom(run, file.size)) return;
      final String path;
      try {
        path = await _send(
          run,
          file,
          hash,
          replaces: keepsBoth ? null : replaces,
        );
      } finally {
        run.sending -= file.size;
      }
      final entry = _entry(
        run,
        file,
        hash,
        path,
        sentAt: _now().millisecondsSinceEpoch,
        copies: copies == null ? const [] : [...copies, path],
      );
      // One write for each file. If the app is closed before it, the Quark
      // recognizes the file when it is offered again.
      await run.ledger.record(await _date(run, entry));
      _advance(run, file);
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
      if (changed) {
        // Tried again by itself once it has been left alone.
        run.waiting[file.path] = _now().add(ComputerBackupConfig.quietTime);
        if (_isAutomatic) return;
      }
      run.inventory.skips.add(
        file.path,
        changed
            ? ComputerBackupSkip.changed
            : switch (e.reason) {
                UploadFailure.unreadable => ComputerBackupSkip.unreadable,
                UploadFailure.canceled => ComputerBackupSkip.canceled,
                UploadFailure.mismatch ||
                UploadFailure.refused ||
                UploadFailure.baseChanged ||
                UploadFailure.notKept => ComputerBackupSkip.refused,
              },
      );
    }
  }

  ComputerBackupEntry _entry(
    _Run run,
    ComputerFile file,
    String hash,
    String quarkPath, {
    bool dated = false,
    bool elsewhere = false,
    int? sentAt,
    List<String> copies = const [],
  }) => ComputerBackupEntry(
    folder: file.folder,
    relativePath: file.relativePath,
    size: file.size,
    modified: file.modified,
    sha256: hash,
    quarkPath: quarkPath,
    serial: run.serial,
    dated: dated,
    elsewhere: elsewhere,
    sentAt: sentAt,
    copies: copies,
  );

  /// The separate copies of [entry] that are on the Quark. Only once there
  /// are as many as there may be is the Quark asked whether some were deleted.
  Future<List<String>> _separateCopies(
    _Run run,
    ComputerBackupEntry entry,
  ) async {
    final copies = entry.copies.isEmpty ? [entry.quarkPath] : entry.copies;
    if (copies.length < ComputerBackupConfig.maxSeparateCopies) return copies;
    try {
      return [
        for (final copy in copies)
          if (await _isOnQuark(copy, run.serial)) copy,
      ];
    } catch (e) {
      throw UploadInterrupted('$e');
    }
  }

  /// Sends [file], whose hash is [hash], and answers where it landed. One
  /// that arrives damaged is sent once more.
  ///
  /// With [replaces], it takes the place of that copy, wherever that landed.
  /// If someone has edited or deleted that one on the Quark, it lands as a new
  /// file instead, which is the one updated from then on.
  Future<String> _send(
    _Run run,
    ComputerFile file,
    String hash, {
    ComputerBackupEntry? replaces,
  }) async {
    for (var attempt = 1; ; attempt++) {
      final source = await _files.open(file.path);
      if (source == null) throw const UploadFailed(UploadFailure.unreadable);
      try {
        if (source.size != file.size) {
          throw const UploadFailed(UploadFailure.mismatch);
        }
        final slash = replaces?.quarkPath.lastIndexOf('/') ?? 0;
        return await run.uploader.send(
          source: source,
          rootDir:
              replaces?.quarkPath.substring(0, slash) ?? _dirFor(run, file),
          fileName:
              replaces?.quarkPath.substring(slash + 1) ??
              _nameOf(file.relativePath),
          sha256: hash,
          baseSha256: replaces?.sha256,
          serial: serialOrNull(run.serial),
          shouldStop: () => _shouldStop(run),
        );
      } on UploadFailed catch (e) {
        if (e.reason == UploadFailure.baseChanged && replaces != null) {
          replaces = null;
          attempt--;
          continue;
        }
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
    required this.inventory,
    required this.waiting,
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

  /// Hashes read before their file is sent, by path.
  final Map<String, String> hashes = {};

  /// What the folders hold.
  final _Inventory inventory;

  /// The files that wait their turn, and when it comes.
  final Map<String, DateTime> waiting;

  /// The files whose match somewhere else in the home is gone.
  final Set<String> lost = {};

  /// Where the Quark already holds what the files to send hold, by hash, and
  /// how many of them it was asked about.
  final Map<String, KnownFile> elsewhere = {};
  int prepared = 0;
  Future<void>? preparing;

  /// Set once the Quark failed to say what it holds.
  bool knownStopped = false;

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

/// What the added folders held when they were last looked at, kept up to date
/// by the runs that look at a few files, so that a changed file does not take
/// reading every folder again to say how many there are.
class _Inventory {
  /// What a scan of every folder found. What was deleted on the Quark is known from [before], until it is checked
  /// again.
  _Inventory(ComputerBackupScan scan, {_Inventory? before})
    : folders = {for (final folder in scan.folders) folder.path: folder},
      skips = scan.skips,
      deletedCheckedAt = before?.deletedCheckedAt {
    final gone = before?.deleted ?? const <String>{};
    for (final file in scan.files) {
      (_files[file.folder] ??= {}).add(file.relativePath);
      if (gone.isNotEmpty && gone.contains(file.path)) deleted.add(file.path);
    }
  }

  /// How each folder went.
  final Map<String, ComputerFolderScan> folders;

  /// What was not copied.
  final ComputerBackupSkips skips;

  /// The files that are not on the Quark as they are now, by path.
  final Set<String> left = {};

  /// The files whose copy was deleted on the Quark, by path, and when that
  /// was last checked.
  Set<String> deleted = {};
  DateTime? deletedCheckedAt;

  /// Whether a run has got through everything since [folders] were read.
  bool isComplete = false;

  final Map<String, Set<String>> _files = {};

  /// How many files there are to back up.
  int get total => _files.values.fold(0, (sum, files) => sum + files.length);

  /// How many of them the Quark holds.
  int get backedUp => total - left.length - deleted.length;

  /// Whether [file] is one of them.
  bool holds(ComputerFile file) =>
      _files[file.folder]?.contains(file.relativePath) ?? false;

  /// Takes in [scan], which looked at just the paths in [only].
  void update(
    ComputerBackupScan scan,
    Map<String, Set<String>> only, {
    required int maxFiles,
  }) {
    final found = {for (final file in scan.files) file.path};
    for (final folder in scan.folders) {
      final paths = only[folder.path]!;
      final before = folders[folder.path];
      final isRead = folder.state == ComputerFolderState.read;
      folders[folder.path] = ComputerFolderScan(
        path: folder.path,
        state: folder.state,
        leftOut: isRead ? before?.leftOut ?? 0 : 0,
        unreadable: {...?before?.unreadable, ...folder.unreadable},
      );
      // A drive that was unplugged takes nothing off the list.
      if (!isRead) continue;
      _forget(folder.path, paths, found);
    }
    skips.addNamed(scan.skips);
    var count = total;
    final leftOut = <String, int>{};
    for (final file in scan.files) {
      final files = _files[file.folder] ??= {};
      if (files.contains(file.relativePath)) continue;
      if (count >= maxFiles) {
        leftOut[file.folder] = (leftOut[file.folder] ?? 0) + 1;
        continue;
      }
      files.add(file.relativePath);
      count++;
    }
    for (final MapEntry(key: path, value: more) in leftOut.entries) {
      final folder = folders[path]!;
      folders[path] = ComputerFolderScan(
        path: path,
        state: folder.state,
        leftOut: math.max(folder.leftOut, more),
        unreadable: folder.unreadable,
      );
    }
  }

  /// Drops everything in [folder], which is not backed up any more.
  void removeFolder(String folder) {
    bool isInside(String path) => isWithin(path, folder);
    folders.remove(folder);
    _files.remove(folder);
    left.removeWhere(isInside);
    deleted.removeWhere(isInside);
    skips.removeWhere(isInside);
  }

  /// Drops what was known of [paths] in [folder] and of everything inside
  /// them, except the files in [found].
  void _forget(String folder, Set<String> paths, Set<String> found) {
    final files = _files[folder] ?? const {};
    // Only a path that was no file can stand for a folder, and only then is
    // every file looked at.
    final isEach = paths.every(
      (path) => files.contains(path) || found.contains('$folder/$path'),
    );
    bool isUnder(String inside) {
      if (paths.contains('') || paths.contains(inside)) return true;
      for (
        var slash = inside.lastIndexOf('/');
        slash > 0;
        slash = inside.lastIndexOf('/', slash - 1)
      ) {
        if (paths.contains(inside.substring(0, slash))) return true;
      }
      return false;
    }

    bool isGone(String inside) =>
        !found.contains('$folder/$inside') && isUnder(inside);
    if (isEach) {
      for (final path in paths) {
        if (!found.contains('$folder/$path')) files.remove(path);
      }
    } else {
      files.removeWhere(isGone);
    }
    bool isUnderPath(String path) =>
        isWithin(path, folder) &&
        path != folder &&
        isUnder(path.substring(folder.length + 1));
    left.removeWhere(isUnderPath);
    deleted.removeWhere((path) => !found.contains(path) && isUnderPath(path));
    skips.removeWhere(isUnderPath);
  }
}
