import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/phone_backup_background.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/services/phone_backup_library.dart';
import 'package:quark/services/phone_backup_prefs.dart';
import 'package:quark/services/photo_hashes_service.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/shared_library_service.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/app_log.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_path_utils.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/phone_info.dart';
import 'package:quark/utils/upload_config.dart';
import 'package:quark/utils/upload_destination.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Quark and account a backup belongs to.
typedef PhoneBackupAccount = ({
  /// Names the Quark and the account, for the settings and the ledger.
  String key,

  /// The account's home folder on the Quark.
  String home,
});

/// Asks the user which storage device to use: the `pick` of
/// [resolveUploadSerial].
typedef PhoneBackupDevicePicker =
    Future<UploadTarget?> Function(
      List<UploadTarget> targets,
      UploadTarget initial,
      String? notice,
    );

/// Asks the user whether backup may also use mobile data (#5565). False when
/// the question is dismissed, null when it could not be shown.
typedef PhoneBackupMobileDataAsker = Future<bool?> Function();

/// Backs up the phone's photo library to the Quark while the app is open
/// (#4162), and holds the Phone backup settings.
///
/// A run lists every photo and video, skips the ones the ledger says the
/// Quark holds, hashes the rest, asks the Quark which hashes it already
/// knows, and uploads the others with their hash so the Quark verifies each
/// one. A file enters the ledger only once the Quark has accepted it, and
/// then takes the photo's capture date as its modification time on the
/// Quark (#4170), so it sorts by when it was taken rather than when it was
/// uploaded.
/// Nothing is deleted here, on the phone or the Quark; freeing up space on
/// the phone is PhoneFreeUpController's (#4168).
///
/// [start] runs it when the app opens and each time it returns to the
/// foreground. A run waits until the app knows which address reaches the
/// Quark, and one that ended because the Quark was out of reach, or for want
/// of Wi-Fi, starts again once that is back while the app is on screen
/// (#5564). On iOS the phone also wakes the app for it while it is closed
/// (#4164): [wake] answers those with the same run, and a large file goes to
/// the phone's background uploader, as ordinary photos do while the app is
/// open (#5568). A long wake reaches a Quark away from home over a remote
/// connection that ends with it (#5566, #5567). Every platform and service
/// call is a constructor parameter, so a test passes fakes.
///
/// Originals that are only in iCloud come last (#5570). Unless it is a short
/// background wake, a run downloads them a few at a time once everything
/// already on the phone is sent, uploads each, and deletes the temporary
/// copy. It leaves the rest for later when the phone runs low on space.
///
/// It also answers the Phone backup screen (#4166) from the ledger: when a
/// run last finished, the newest capture date the Quark holds, what could
/// not be backed up, and whether the phone has gone a week without
/// finishing a run. [retry] runs again for just the items it is given.
///
/// [pending] lists the photos and videos themselves that are not on the
/// Quark yet (#4452, #4736): the phone's library less what the Quark holds,
/// each waiting, uploading, waiting on iCloud, deleted on the Quark, or
/// failed. [checkLibrary] and full runs reconcile the ledger against the
/// Quark's `known-hashes`, falling back to the local ledger when offline.
/// [backUpPending] runs for all of them.
///
/// Photos go to the account's home on the chosen storage device, or, with
/// [PhoneBackupSettings.toSharedLibrary] on, to the household's shared
/// library (#4181). A run asks the Quark for that library each time and ends
/// when it gets no answer, so a photo is never sent to the wrong one of the
/// two. What is backed up already stays where it is.
class PhoneBackupController extends ChangeNotifier with WidgetsBindingObserver {
  /// Creates a controller. The defaults are the real phone and the real
  /// Quark.
  PhoneBackupController({
    ResumableUploadClient? client,
    Future<Set<String>> Function(List<String> hashes)? knownHashes,
    Future<BackupHashesResult> Function(List<String> hashes)? knownHashesStatus,
    Future<void> Function(
          String filePath, {
          String? serial,
          required DateTime modifiedAt,
        })
        setModifiedTime =
        FilesService.setModifiedTime,
    Future<PhoneBackupAccess> Function({bool request}) access =
        PhoneBackupLibrary.access,
    Future<void> Function() chooseAllowedPhotos =
        PhoneBackupLibrary.chooseAllowedPhotos,
    Future<List<PhoneBackupAsset>> Function() listAssets =
        PhoneBackupLibrary.list,
    Future<PhoneBackupOpened> Function(PhoneBackupAsset asset) openAsset =
        PhoneBackupLibrary.open,
    Future<PhoneBackupDownload> Function(
          PhoneBackupAsset asset, {
          required Future<void> canceled,
        })
        downloadAsset =
        PhoneBackupLibrary.download,
    Future<Uint8List?> Function(String assetId) thumbnail =
        PhoneBackupLibrary.thumbnail,
    Future<bool> Function() isOnWifi = phoneIsOnWifi,
    Future<bool> Function() isCharging = phoneIsCharging,
    PhoneBackupBackground background = const PhoneBackupBackgroundChannel(),
    Future<void> Function()? askNotifications,
    Future<String> Function() deviceModel = phoneModel,
    Future<List<StorageDevice>> Function() listDevices = listDevicesFresh,
    Future<String?> Function({
          required PhoneBackupDevicePicker pick,
          bool chooseDevice,
        })
        resolveSerial =
        resolveUploadSerial,
    Future<PhoneBackupLedger> Function(String accountKey) openLedger =
        openPhoneBackupLedger,
    Future<UploadSessionStore> Function(String accountKey) openSessions =
        PhoneBackupPrefs.openSessions,
    Future<PhoneBackupSettings> Function(String accountKey) loadSettings =
        PhoneBackupPrefs.loadSettings,
    Future<void> Function(String accountKey, PhoneBackupSettings settings)
        saveSettings =
        PhoneBackupPrefs.saveSettings,
    Future<SharedLibrary> Function() getSharedLibrary =
        SharedLibraryService.get,
    PhoneBackupAccount? Function() account = signedInAccount,
    bool Function()? signInUnreadable,
    bool Function()? isAdmin,
    Listenable? connectionChanges,
    ConnectionMode? Function()? connectionMode,
    Future<void> Function()? connectionSettled,
    Future<void> Function()? connectForWake,
    Future<void> Function()? disconnectAfterWake,
    bool Function() isSupported = runsOnPhone,
    DateTime Function() now = DateTime.now,
    int chunkSizeBytes = UploadConfig.chunkSizeBytes,
    Duration chunkRetryBackoff = UploadConfig.chunkRetryBackoff,
    int handOffMinBytes = PhoneBackupConfig.handOffMinBytes,
    int openHandOffMinBytes = PhoneBackupConfig.openHandOffMinBytes,
    Duration handOffCheckEvery = PhoneBackupConfig.handOffCheckEvery,
    Duration iCloudCheckEvery = PhoneBackupConfig.iCloudCheckEvery,
  }) : _client = client ?? ResumableUploadService.instance,
       _knownHashesStatus =
           knownHashesStatus ??
           (knownHashes != null
               ? (hashes) async =>
                     BackupHashesResult(known: await knownHashes(hashes))
               : PhotoHashesService.knownHashesStatus),
       _setModifiedTime = setModifiedTime,
       _access = access,
       _chooseAllowedPhotos = chooseAllowedPhotos,
       _listAssets = listAssets,
       _openAsset = openAsset,
       _downloadAsset = downloadAsset,
       _thumbnail = thumbnail,
       _isOnWifi = isOnWifi,
       _isCharging = isCharging,
       _background = background,
       _askNotifications =
           askNotifications ??
           LocalAlertsPermissionController.instance.requestPermission,
       _deviceModel = deviceModel,
       _listDevices = listDevices,
       _resolveSerial = resolveSerial,
       _openLedger = openLedger,
       _openSessions = openSessions,
       _loadSettings = loadSettings,
       _saveSettings = saveSettings,
       _getSharedLibrary = getSharedLibrary,
       _account = account,
       _signInUnreadable =
           signInUnreadable ?? (() => AppSettings.instance.sessionUnreadable),
       _isAdmin = isAdmin ?? (() => AppSettings.instance.isAdmin.value),
       _connectionChanges = connectionChanges ?? ConnectionController.instance,
       _connectionMode =
           connectionMode ?? (() => ConnectionController.instance.mode),
       _connectionSettled =
           connectionSettled ?? ConnectionController.instance.whenSettled,
       _connectForWake =
           connectForWake ?? ConnectionController.instance.connectForRun,
       _disconnectAfterWake =
           disconnectAfterWake ?? ConnectionController.instance.endRun,
       _isSupported = isSupported,
       _now = now,
       _chunkSizeBytes = chunkSizeBytes,
       _chunkRetryBackoff = chunkRetryBackoff,
       _handOffMinBytes = handOffMinBytes,
       _openHandOffMinBytes = openHandOffMinBytes,
       _handOffCheckEvery = handOffCheckEvery,
       _iCloudCheckEvery = iCloudCheckEvery;

  /// The app's one controller, which `main` starts.
  static final PhoneBackupController instance = PhoneBackupController();

  /// Whether the app is running on iOS or Android, the only places with a
  /// phone library to back up.
  static bool runsOnPhone() =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// The Quark and account the app is signed in to, or null when it is
  /// signed out.
  static PhoneBackupAccount? signedInAccount() {
    final settings = AppSettings.instance;
    final host = settings.activeHost;
    final username = settings.username;
    if (host == null || username == null || settings.sessionToken == null) {
      return null;
    }
    return (
      key: sha256.convert(utf8.encode('$host\n$username')).toString(),
      home: homePath(username),
    );
  }

  final ResumableUploadClient _client;
  final Future<BackupHashesResult> Function(List<String> hashes)
  _knownHashesStatus;

  Future<Set<String>> _knownHashes(List<String> hashes) async =>
      (await _knownHashesStatus(hashes)).known;
  final Future<void> Function(
    String filePath, {
    String? serial,
    required DateTime modifiedAt,
  })
  _setModifiedTime;
  final Future<PhoneBackupAccess> Function({bool request}) _access;
  final Future<void> Function() _chooseAllowedPhotos;
  final Future<List<PhoneBackupAsset>> Function() _listAssets;
  final Future<PhoneBackupOpened> Function(PhoneBackupAsset asset) _openAsset;
  final Future<PhoneBackupDownload> Function(
    PhoneBackupAsset asset, {
    required Future<void> canceled,
  })
  _downloadAsset;
  final Future<Uint8List?> Function(String assetId) _thumbnail;
  final Future<bool> Function() _isOnWifi;
  final Future<bool> Function() _isCharging;
  final PhoneBackupBackground _background;
  final Future<void> Function() _askNotifications;
  final Future<String> Function() _deviceModel;
  final Future<List<StorageDevice>> Function() _listDevices;
  final Future<String?> Function({
    required PhoneBackupDevicePicker pick,
    bool chooseDevice,
  })
  _resolveSerial;
  final Future<PhoneBackupLedger> Function(String accountKey) _openLedger;
  final Future<UploadSessionStore> Function(String accountKey) _openSessions;
  final Future<PhoneBackupSettings> Function(String accountKey) _loadSettings;
  final Future<void> Function(String accountKey, PhoneBackupSettings settings)
  _saveSettings;
  final Future<SharedLibrary> Function() _getSharedLibrary;
  final PhoneBackupAccount? Function() _account;
  final bool Function() _signInUnreadable;

  /// Whether the signed-in account is an admin, which decides which storage
  /// devices a backup may go to (#5140).
  final bool Function() _isAdmin;

  /// Fires when [_connectionMode] may have changed.
  final Listenable _connectionChanges;
  final ConnectionMode? Function() _connectionMode;

  /// Completes once [_connectionMode] can be relied on, within a bound.
  final Future<void> Function() _connectionSettled;

  /// Finds the Quark for a background wake, at home or over remote access.
  final Future<void> Function() _connectForWake;

  /// Ends what [_connectForWake] started, also while it still connects.
  final Future<void> Function() _disconnectAfterWake;
  final bool Function() _isSupported;
  final DateTime Function() _now;
  final int _chunkSizeBytes;
  final Duration _chunkRetryBackoff;
  final int _handOffMinBytes;
  final int _openHandOffMinBytes;
  final Duration _handOffCheckEvery;
  final Duration _iCloudCheckEvery;

  PhoneBackupSettings _settings = const PhoneBackupSettings();
  PhoneBackupAccess? _photoAccess;
  PhoneBackupStatus _status = const PhoneBackupStatus();
  String? _deviceName;

  /// The household's shared library as last heard from the Quark, null
  /// before it has answered.
  SharedLibrary? _sharedLibrary;
  bool _running = false;
  String? _runningAccountKey;
  bool _loaded = false;
  bool _started = false;
  bool _listening = false;
  Future<void> Function()? _afterWake;

  /// The wakes going on. The last one to end disconnects.
  int _wakes = 0;

  /// Completes when the phone takes back the time of the wakes going on.
  Completer<void> _wakeStopped = Completer<void>();

  /// The end of the wakes' connection. It starts as soon as the phone takes the
  /// time back, so an iPhone, which ends an app that answers late, waits at
  /// most [PhoneBackupConfig.disconnectTimeout] in all.
  Future<void>? _disconnecting;

  /// The search for the Quark going on, which wakes share.
  Future<void>? _connectingForWake;

  /// The run going now, which a second caller waits on rather than starting
  /// another.
  Future<void>? _current;

  /// Whether the run going now has reached the originals only in iCloud.
  bool _isGettingFromICloud = false;

  /// Whether the run going now has nothing left but its hand-offs.
  bool _isAwaitingHandOffs = false;

  /// Set when a run was asked for while [_isGettingFromICloud] or
  /// [_isAwaitingHandOffs]. Those can take long, so they give way to another
  /// run, which starts with whatever is new on the phone.
  bool _runAgain = false;

  /// The connection as [_onConnectionChanged] last saw it.
  ConnectionMode? _lastMode;

  /// Whether the Quark came in reach at another address during the run going
  /// now, which may be failing against the old one.
  bool _reachedDuringRun = false;

  /// Looks for Wi-Fi while the last run stopped for it.
  Timer? _wifiTimer;

  /// The mobile data question on screen now, which a second tap on the
  /// switch waits on rather than asking again (#5565).
  Future<bool?>? _askingMobileData;

  /// Set when the phone takes back the time it gave a background wake.
  bool _stopRequested = false;
  bool _disposed = false;

  /// The ledger and session store of the account last used, opened once.
  String? _openedKey;
  Future<void>? _opening;
  PhoneBackupLedger? _ledger;
  UploadSessionStore? _sessions;

  /// The assets the last listing found, null before one. A failure for an
  /// asset no longer on the phone is not shown, and [pending] is these less
  /// what the ledger holds.
  List<PhoneBackupAsset>? _listed;

  /// The assets a run is sending now.
  final Set<String> _sending = {};

  /// The assets the phone's background uploader is sending (#4164).
  final Set<String> _handedOff = {};

  /// The assets this launch's runs found only in iCloud.
  final Set<String> _inICloud = {};

  Future<void>? _checkFuture;
  String? _checkAccountKey;
  bool _checkReconciling = false;
  bool _quarkUnverified = false;
  bool _indexComplete = true;
  bool _hasUnavailableDrive = false;
  int _lastHashEpoch = 0;
  Object? _libraryError;

  /// Whether this platform has a phone library. Settings hides the section
  /// when it does not.
  bool get isSupported => _isSupported();

  /// Whether backup also runs while the app is closed: iOS (#4164) and
  /// Android (#4165). Settings shows Only while charging when it does.
  bool get runsInBackground => _isSupported() && _background.isAvailable;

  /// The signed-in account's settings, the defaults until [load] has read
  /// them.
  PhoneBackupSettings get settings => _settings;

  /// How much of the library the phone lets the app read, null until it has
  /// been asked.
  PhoneBackupAccess? get photoAccess => _photoAccess;

  /// Where the backup stands, for the Photos status line.
  PhoneBackupStatus get status => _status;

  /// The chosen storage device's name, null when none is chosen or the
  /// devices have not been listed.
  String? get deviceName => _deviceName;

  /// Whether this account has a shared library new photos could go to
  /// (#4181), as last heard from the Quark. Until it has answered, only a
  /// phone already sending there offers it, so the choice can be undone.
  bool get offersSharedLibrary =>
      _sharedLibrary?.enabled ?? _settings.toSharedLibrary;

  /// Whether a run is going.
  bool get isRunning => _running;

  /// Whether [load] or a run has read the current account's state (or
  /// confirmed no account is signed in), so the history getters below can be
  /// shown.
  bool get isLoaded => _loaded;

  /// When a run last got through the whole library, from the ledger. Null
  /// before one has, or before [load].
  DateTime? get lastFinishedAt => _ledger?.lastFinishedAt;

  /// The newest capture date among the photos the Quark holds, from the
  /// ledger.
  DateTime? get newestCapture => _ledger?.newestCapture;

  /// The photos and videos the last attempt could not back up, newest
  /// first, leaving out any the phone no longer has.
  List<PhoneBackupFailure> get failures {
    final listed = _listed == null
        ? null
        : {for (final asset in _listed!) asset.id};
    return [
      for (final failure in _ledger?.failures ?? const <PhoneBackupFailure>[])
        if (listed == null || listed.contains(failure.assetId)) failure,
    ]..sort((a, b) => b.at.compareTo(a.at));
  }

  /// Whether the last library check or run could not confirm the local ledger
  /// with the Quark, leaving counts on the phone's last record (#4736).
  bool get isQuarkUnverified => _quarkUnverified;

  /// Whether the Quark's background hash index pass was idle on the last
  /// check (#3701).
  bool get isIndexComplete => _indexComplete;

  /// Whether any recorded hash sat on an unplugged USB drive on the last
  /// check (#3701).
  bool get hasUnavailableDrive => _hasUnavailableDrive;

  /// The last photo library hash epoch reported by the Quark (#3701).
  int get lastHashEpoch => _lastHashEpoch;

  /// The assets listed on this phone during the last library read, or null
  /// before one.
  int? get listedCount => _listed?.length;

  /// The photos and videos on this phone the Quark does not hold (#4452,
  /// #4736), newest first, each with where it stands. Null until the library
  /// has been read, by a run or by [checkLibrary].
  ///
  /// Only the assets the phone lets the app see are here: with
  /// [PhoneBackupAccess.limited] the rest cannot be checked at all.
  List<PhoneBackupPending>? get pending {
    final listed = _listed;
    final ledger = _ledger;
    if (listed == null ||
        ledger == null ||
        _photoAccess == PhoneBackupAccess.denied) {
      return null;
    }
    final sendingHere = _runningAccountKey == _openedKey;
    final failed = {
      for (final failure in ledger.failures) failure.assetId: failure,
    };
    return [
      for (final asset in listed)
        if (!_isBackedUp(ledger, asset))
          PhoneBackupPending(
            asset: asset,
            failure: failed[asset.id],
            state:
                (sendingHere && _sending.contains(asset.id)) ||
                    _handedOff.contains(asset.id)
                ? PhoneBackupItemState.uploading
                : failed.containsKey(asset.id)
                ? PhoneBackupItemState.failed
                : _inICloud.contains(asset.id)
                ? PhoneBackupItemState.waitingOnICloud
                : _isRemovedOnQuark(ledger, asset)
                ? PhoneBackupItemState.removedFromQuark
                : PhoneBackupItemState.waiting,
          ),
    ]..sort((a, b) => b.asset.created.compareTo(a.asset.created));
  }

  /// What stopped the last [checkLibrary], null when it read the library.
  Object? get libraryError => _libraryError;

  /// Whether [checkLibrary] is reading the phone's library for the current
  /// account.
  bool get isCheckingLibrary =>
      _checkFuture != null &&
      _checkAccountKey != null &&
      _checkAccountKey == _openedKey;

  /// Reads which photos and videos the phone holds now, so [pending] is
  /// current before a run has listed them. When [reconcile] is true (the
  /// default), also confirms recorded hashes against the Quark so items deleted
  /// or trashed on the Quark stop counting as backed up (#4736), falling back
  /// to the local ledger with [isQuarkUnverified] set if the Quark cannot be
  /// reached.
  ///
  /// When [onProgress] is given, reports `(checked, total)` across bounded
  /// `known-hashes` batches while reconciling recorded hashes.
  ///
  /// Reads nothing while the phone lets the app see none, signed out, or off
  /// iOS and Android.
  Future<void> checkLibrary({
    bool reconcile = true,
    void Function(int checked, int total)? onProgress,
  }) {
    final account = _account();
    if (account == null || !_isSupported()) return Future<void>.value();
    final existing = _checkFuture;
    if (existing != null &&
        _checkAccountKey == account.key &&
        (!reconcile || _checkReconciling)) {
      return existing;
    }
    _checkAccountKey = account.key;
    _checkReconciling = reconcile;
    late final Future<void> check;
    check = _checkLibraryFor(
      account,
      () => identical(_checkFuture, check),
      reconcile: reconcile,
      onProgress: onProgress,
    );
    _checkFuture = check;
    _notify();
    return check;
  }

  Future<void> _checkLibraryFor(
    PhoneBackupAccount account,
    bool Function() isCurrentCheck, {
    required bool reconcile,
    void Function(int checked, int total)? onProgress,
  }) async {
    try {
      await _openFor(account.key);
      if (!_isCurrentAccount(account.key)) return;
      final access = await _access();
      if (!_isCurrentAccount(account.key)) return;
      _photoAccess = access;
      _libraryError = null;
      if (access == PhoneBackupAccess.denied) {
        _listed = null;
        _quarkUnverified = false;
        return;
      }
      final assets = await _listAssets();
      if (!_isCurrentAccount(account.key)) return;
      _listed = assets;
      final ledger = _ledger;
      if (ledger != null &&
          reconcile &&
          !(_running && _runningAccountKey == account.key)) {
        try {
          await _reconcileLedger(
            account.key,
            ledger,
            assets,
            onProgress: onProgress,
          );
          if (!_isCurrentAccount(account.key)) return;
          _quarkUnverified = false;
        } catch (e) {
          debugPrint('[phone_backup_controller.dart] Reconcile failed: $e');
          if (!_isCurrentAccount(account.key)) return;
          _quarkUnverified = true;
        }
      }
      if (ledger != null && !_running && _isCurrentAccount(account.key)) {
        final backedUp = [
          for (final asset in assets)
            if (_isBackedUp(ledger, asset)) asset,
        ].length;
        _status = PhoneBackupStatus(
          phase: _status.phase,
          total: assets.length,
          backedUp: backedUp,
          failed: failures.length,
          waitingOnICloud: _status.waitingOnICloud,
          isLowOnSpace: _status.isLowOnSpace,
          finishedAt: _status.finishedAt ?? ledger.lastFinishedAt,
        );
      }
    } catch (e) {
      if (_isCurrentAccount(account.key)) _libraryError = e;
    } finally {
      if (isCurrentCheck()) {
        _checkFuture = null;
        _checkAccountKey = null;
        _checkReconciling = false;
      }
      if (_isCurrentAccount(account.key)) _notify();
    }
  }

  /// Runs a backup of everything in [pending].
  Future<void> backUpPending() =>
      retry([for (final item in pending ?? const []) item.asset.id]);

  /// The later of the last finished run and when backup was last turned on,
  /// which [needsCatchUp] and the phone's own reminder (#5572) count from.
  /// Null with backup off or signed out.
  DateTime? get catchUpFrom => _settings.catchUpFrom(lastFinishedAt);

  /// Whether backup is on but no run has finished in
  /// [PhoneBackupConfig.catchUpAfter], counted from [catchUpFrom].
  bool get needsCatchUp {
    final since = catchUpFrom;
    return since != null &&
        _now().difference(since) >= PhoneBackupConfig.catchUpAfter;
  }

  /// A small thumbnail of the phone's asset [assetId], null when the phone
  /// cannot make one.
  Future<Uint8List?> thumbnail(String assetId) => _thumbnail(assetId);

  /// Runs a backup of just [assetIds], the way a full run would back them
  /// up. While a run is going, answers that run, which tries them anyway.
  Future<void> retry(Iterable<String> assetIds) async {
    final only = assetIds.toSet();
    if (only.isNotEmpty) await run(only: only);
  }

  /// Runs a backup of every item in [failures].
  Future<void> retryAll() =>
      retry([for (final failure in failures) failure.assetId]);

  /// Subset of [assetIds] currently listed on this phone and confirmed held on
  /// the Quark in the ledger at their current modification timestamp (excluding
  /// items marked `removedOnQuark`).
  Set<String> backedUpIds(Iterable<String> assetIds) {
    final listed = _listed;
    final ledger = _ledger;
    if (listed == null ||
        ledger == null ||
        _photoAccess == PhoneBackupAccess.denied) {
      return const {};
    }
    final byId = {for (final asset in listed) asset.id: asset};
    return {
      for (final id in assetIds)
        if (byId[id] case final asset? when _isBackedUp(ledger, asset)) id,
    };
  }

  /// Main-file ledger entry recorded for [assetId], or null when never backed
  /// up. Lets backup status distinguish an edited phone photo from a brand-new
  /// photo waiting to back up.
  PhoneBackupLedgerEntry? mainLedgerEntry(String assetId) =>
      _ledger?.entry(assetId, PhoneBackupFile.mainPart);

  /// Runs a backup now, and again each time the app returns to the
  /// foreground or the signed-in account changes. A run the connection
  /// stopped starts again when it is back. Does nothing off iOS and Android.
  ///
  /// [afterWake] is passed to [listenForWakes].
  void start({Future<void> Function()? afterWake}) {
    if (_started || !_isSupported()) return;
    _started = true;
    listenForWakes(afterWake: afterWake);
    WidgetsBinding.instance.addObserver(this);
    // A sign-in moves the token and a switch of Quark moves the host;
    // either can put another account's backup in front of this controller.
    AppSettings.instance.activeHostNotifier.addListener(_onAccountChanged);
    AppSettings.instance.sessionTokenNotifier.addListener(_onAccountChanged);
    _lastMode = _connectionMode();
    _connectionChanges.addListener(_onConnectionChanged);
    _onAccountChanged();
  }

  void _onConnectionChanged() {
    final mode = _connectionMode();
    if (mode == _lastMode) return;
    _lastMode = mode;
    if (mode == null || mode == ConnectionMode.offline) return;
    if (_current != null) {
      _reachedDuringRun = true;
    } else {
      unawaited(_continueStopped());
    }
  }

  /// Runs again if the last run stopped for want of the Quark or of Wi-Fi and
  /// that is back. Only while the app is on screen: a return to it runs
  /// anyway, and the phone's own wakes keep to Only while charging.
  Future<void> _continueStopped() async {
    bool stoppedFor(PhoneBackupPhase phase) =>
        !_disposed &&
        _current == null &&
        _settings.enabled &&
        _status.phase == phase;
    final onScreen = switch (WidgetsBinding.instance.lifecycleState) {
      null || AppLifecycleState.resumed => true,
      _ => false,
    };
    if (!onScreen || _connectionMode() == ConnectionMode.offline) return;
    if (stoppedFor(PhoneBackupPhase.interrupted) ||
        (stoppedFor(PhoneBackupPhase.waitingForWifi) &&
            await _isOnWifi() &&
            stoppedFor(PhoneBackupPhase.waitingForWifi))) {
      await run();
    }
  }

  void _onRunEnded() {
    _current = null;
    _wifiTimer?.cancel();
    if (!_started || _disposed) return;
    if (_status.phase == PhoneBackupPhase.waitingForWifi) {
      _wifiTimer = Timer.periodic(
        PhoneBackupConfig.wifiRecheckInterval,
        (_) => unawaited(_continueStopped()),
      );
    }
    if (_reachedDuringRun) {
      _reachedDuringRun = false;
      unawaited(_continueStopped());
    }
  }

  void _onAccountChanged() => unawaited(load().then((_) => run()));

  /// Answers the phone's background wakes with [wake] (#4164). [start]
  /// calls it; so does the app's background entry point, which iOS starts
  /// without a screen when it wakes a closed app.
  ///
  /// [afterWake] runs once a wake's run is over and before the phone is told
  /// so, since the phone may stop the app right after (#5572).
  void listenForWakes({Future<void> Function()? afterWake}) {
    if (_listening || !runsInBackground) return;
    _listening = true;
    _afterWake = afterWake;
    _background.listen(onWake: wake, onStop: stopWake);
  }

  /// Backs up because the phone woke the app in the background: the same
  /// run as the foreground, or the one already going. A [PhoneBackupWake.refresh]
  /// backs up only the newest few photos. While the run goes, its progress is
  /// reported for Android's notification (#4165).
  ///
  /// The run first looks for the Quark at home and then over remote access
  /// (#5566), and the connection it made ends with it: when the run is done,
  /// when it fails, and when the phone takes the time back. A
  /// [PhoneBackupWake.refresh] is too short to connect and stays at home.
  ///
  /// Does nothing with backup off, or with Only while charging on and the
  /// phone on battery. Completes with false when the phone took the time
  /// back before the run was done, or would not let the saved sign-in be read
  /// (#5602).
  Future<bool> wake(PhoneBackupWake wake) async {
    final account = _account();
    if (account == null && _signInUnreadable()) {
      AppLog.instance.info(
        'Phone backup did not run: the phone would not let the saved sign-in '
        'be read',
      );
      return false;
    }
    if (account == null || !_isSupported()) return true;
    final settings = await _loadSettings(account.key);
    if (!settings.enabled) return true;
    if (settings.chargingOnly && !await _isCharging()) return true;
    String? reported;
    void report() {
      if (_status.phase != PhoneBackupPhase.running || _status.total == 0) {
        return;
      }
      final text = PhoneBackupText.notification(_status);
      if (text == reported) return;
      reported = text;
      unawaited(
        _background.progress(
          title: PhoneBackupText.title,
          text: text,
          foreground: needsForeground(_status),
        ),
      );
    }

    if (_wakes++ == 0) {
      _wakeStopped = Completer<void>();
      _disconnecting = null;
    }
    final stopped = _wakeStopped;
    addListener(report);
    try {
      if (_current == null && _connectsFor(wake)) {
        await _findQuark(settings, stopped.future);
      }
      if (!stopped.isCompleted) {
        final run = _runInternal(
          maxFiles: wake == PhoneBackupWake.refresh
              ? PhoneBackupConfig.refreshWakeMaxFiles
              : null,
          fromWake: true,
        );
        // A request going when the phone took the time back can take longer
        // to give up than the phone waits.
        await Future.any([
          run,
          stopped.future.then(
            (_) => run.timeout(
              PhoneBackupConfig.stoppedRunGrace,
              onTimeout: () {},
            ),
          ),
        ]);
      }
    } finally {
      removeListener(report);
      if (--_wakes == 0) await (_disconnecting ??= _disconnect());
    }
    final finished = !_stopRequested && !stopped.isCompleted;
    await _afterWake?.call();
    return finished;
  }

  /// Whether [wake] has the time to connect over remote access. An iPhone's
  /// [PhoneBackupWake.refresh] lasts about 30 seconds, which connecting alone
  /// could use up (#5567).
  static bool _connectsFor(PhoneBackupWake wake) =>
      wake == PhoneBackupWake.processing;

  /// Looks for the Quark before a wake's run, until [stopped]. A phone off
  /// Wi-Fi with Wi-Fi only on does not look: its run ends before the first
  /// request anyway. Whatever goes wrong here, the run still tries the home
  /// address.
  Future<void> _findQuark(
    PhoneBackupSettings settings,
    Future<void> stopped,
  ) async {
    if (settings.wifiOnly && !await _isOnWifi()) return;
    final connecting = _connectingForWake ??= _connectForWake()
        .catchError((Object e) {
          debugPrint('[phone_backup_controller.dart] Cannot connect: $e');
        })
        .whenComplete(() => _connectingForWake = null);
    await Future.any([connecting, stopped]);
  }

  /// Ends a wake's connection, without letting a slow end hold up the answer
  /// the phone is waiting for.
  Future<void> _disconnect() async {
    try {
      await _disconnectAfterWake().timeout(PhoneBackupConfig.disconnectTimeout);
    } catch (e) {
      debugPrint('[phone_backup_controller.dart] Cannot disconnect: $e');
    }
  }

  /// Whether a run at [status] still has more than
  /// [PhoneBackupConfig.foregroundServiceThreshold] files to go, which on
  /// Android makes a background run a foreground service with a
  /// notification.
  static bool needsForeground(PhoneBackupStatus status) =>
      status.total - status.backedUp - status.failed - status.waitingOnICloud >
      PhoneBackupConfig.foregroundServiceThreshold;

  /// Asks the run going now to stop before its next file or chunk: the
  /// phone is taking back the time it gave a background wake. The wake's own
  /// remote connection ends at once, which also ends a request going over it
  /// and a connection still being made.
  void stopWake() {
    if (_current != null) _stopRequested = true;
    if (_wakes == 0 || _wakeStopped.isCompleted) return;
    _wakeStopped.complete();
    _disconnecting = _disconnect();
  }

  /// Asks the phone for the next background wakes as [settings] set them,
  /// or cancels them with backup off.
  Future<void> _schedule(PhoneBackupSettings settings) async {
    if (!runsInBackground) return;
    await _background.schedule(
      enabled: settings.enabled,
      chargingOnly: settings.chargingOnly,
      wifiOnly: settings.wifiOnly,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(run());
  }

  @override
  void dispose() {
    _disposed = true;
    _wifiTimer?.cancel();
    if (_started) {
      _connectionChanges.removeListener(_onConnectionChanged);
      WidgetsBinding.instance.removeObserver(this);
      AppSettings.instance.activeHostNotifier.removeListener(_onAccountChanged);
      AppSettings.instance.sessionTokenNotifier.removeListener(
        _onAccountChanged,
      );
    }
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  bool _isCurrentAccount(String accountKey) =>
      _openedKey == accountKey && _account()?.key == accountKey;

  /// Reads the signed-in account's settings and ledger and, when backup is
  /// on, what the phone allows and the chosen device's name.
  Future<void> load() async {
    final account = _account();
    if (account == null) {
      _settings = const PhoneBackupSettings();
      _openedKey = null;
      _opening = null;
      _ledger = null;
      _sessions = null;
      _listed = null;
      _libraryError = null;
      _checkFuture = null;
      _checkAccountKey = null;
      _checkReconciling = false;
      _quarkUnverified = false;
      _handedOff.clear();
      _inICloud.clear();
      _status = const PhoneBackupStatus();
      _deviceName = null;
      _sharedLibrary = null;
      _loaded = true;
      _notify();
      await _schedule(_settings);
      return;
    }
    final settings = await _loadSettings(account.key);
    if (_account()?.key != account.key) return;
    _settings = settings;
    await _openFor(account.key);
    if (!_isCurrentAccount(account.key)) return;
    _notify();
    await _schedule(_settings);
    unawaited(refreshSharedLibrary());
    if (!_settings.enabled || !_isCurrentAccount(account.key)) return;
    final access = await _access();
    if (!_isCurrentAccount(account.key)) return;
    _photoAccess = access;
    if (access == PhoneBackupAccess.denied) _listed = null;
    _notify();
    await _refreshDeviceName();
  }

  /// Opens [accountKey]'s ledger and session store, once however many
  /// callers ask at the same time. A newly opened ledger seeds [status]
  /// with how its last run ended.
  Future<void> _openFor(String accountKey) {
    final opening = _opening;
    if (opening != null && _openedKey == accountKey) return opening;
    _openedKey = accountKey;
    _sharedLibrary = null;
    if (_checkAccountKey != accountKey) {
      _checkFuture = null;
      _checkAccountKey = null;
      _checkReconciling = false;
    }
    return _opening = () async {
      try {
        final ledger = await _openLedger(accountKey);
        final sessions = await _openSessions(accountKey);
        if (!_isCurrentAccount(accountKey)) {
          if (_openedKey == accountKey) {
            _openedKey = null;
            _opening = null;
          }
          return;
        }
        _ledger = ledger;
        _sessions = sessions;
        _listed = null;
        _libraryError = null;
        _quarkUnverified = false;
        _handedOff.clear();
        _inICloud.clear();
        _loaded = true;
        if (_running && _runningAccountKey == accountKey) return;
        final last = ledger.lastRun;
        _status = PhoneBackupStatus(
          total: last?.total ?? 0,
          backedUp: last?.backedUp ?? 0,
          waitingOnICloud: last?.waitingOnICloud ?? 0,
          failed: ledger.failures.length,
          finishedAt: last?.at,
        );
      } catch (_) {
        if (_openedKey == accountKey) _opening = null;
        rethrow;
      }
    }();
  }

  /// Asks the Quark whether this account has a shared library, for
  /// [offersSharedLibrary]. No answer keeps the last one.
  Future<void> refreshSharedLibrary() async {
    final account = _account();
    if (account == null || !_isSupported()) return;
    try {
      final library = await _getSharedLibrary();
      if (_account()?.key != account.key) return;
      _sharedLibrary = library;
      _notify();
    } catch (e) {
      debugPrint('[phone_backup_controller.dart] No shared library answer: $e');
    }
  }

  Future<void> _refreshDeviceName() async {
    final serial = _settings.serial;
    try {
      final devices = serial == null
          ? const <StorageDevice>[]
          : await _listDevices();
      _deviceName = devices
          .where((device) => device.serial == serial)
          .map((device) => device.name)
          .firstOrNull;
    } catch (e) {
      // The row falls back to a name that needs no listing.
      debugPrint('[phone_backup_controller.dart] Cannot name the device: $e');
    }
    _notify();
  }

  Future<void> _save(PhoneBackupSettings settings) async {
    final account = _account();
    _settings = settings;
    _notify();
    if (account != null) await _saveSettings(account.key, settings);
    await _schedule(settings);
  }

  /// Turns backup on or off. Turning it on asks the phone for full access
  /// to the photo library, asks [pick] for a storage device when none is
  /// chosen and there is no default, names the phone after its model, and
  /// starts a run. An account that is not an admin is never asked: its
  /// backup goes to its home, which is on built-in storage alone (#5140).
  ///
  /// Backup stays off when the phone refuses access or the user dismisses
  /// the device picker. Throws when the storage devices cannot be listed.
  ///
  /// [askMobileData] is asked last, once per account on this phone (#5565),
  /// and only a yes turns [PhoneBackupSettings.wifiOnly] off. Nothing is
  /// saved until it is answered, so no run starts before then. Without an
  /// answer **Wi-Fi only** stays on and the question waits for next time.
  Future<void> setEnabled(
    bool enabled, {
    required PhoneBackupDevicePicker pick,
    PhoneBackupMobileDataAsker? askMobileData,
  }) async {
    if (!enabled) {
      await _save(_settings.copyWith(enabled: false));
      return;
    }
    _photoAccess = await _access(request: true);
    if (_photoAccess == PhoneBackupAccess.denied) _listed = null;
    _notify();
    if (_photoAccess == PhoneBackupAccess.denied) return;
    final serial = !_isAdmin()
        ? ''
        : _settings.serial ?? await _resolveSerial(pick: pick);
    if (serial == null) return;
    final phoneName = _settings.phoneName.isEmpty
        ? cleanPhoneName(await _deviceModel())
        : _settings.phoneName;
    final accountKey = _account()?.key;
    final useMobileData = _settings.mobileDataAsked
        ? null
        : await (_askingMobileData ??= askMobileData?.call().whenComplete(
            () => _askingMobileData = null,
          ));
    if (_account()?.key != accountKey) return;
    await _save(
      _settings.copyWith(
        enabled: true,
        serial: serial,
        phoneName: phoneName,
        wifiOnly: useMobileData == true ? false : null,
        mobileDataAsked: useMobileData == null ? null : true,
        // The seven-day warning counts from here until a run finishes.
        enabledAt: _settings.enabled ? null : _now(),
      ),
    );
    await _refreshDeviceName();
    // A long background run shows its progress on Android, and the phone
    // reminds its owner of a missed backup (#5572).
    if (runsInBackground) unawaited(_askNotifications());
    unawaited(run());
  }

  /// Sets whether a run waits for Wi-Fi. Turning it off starts a run, since
  /// one may have been waiting.
  Future<void> setWifiOnly(bool wifiOnly) async {
    await _save(_settings.copyWith(wifiOnly: wifiOnly));
    if (!wifiOnly) unawaited(run());
  }

  /// Sets whether a background run waits for the phone to be charging.
  Future<void> setChargingOnly(bool chargingOnly) =>
      _save(_settings.copyWith(chargingOnly: chargingOnly));

  /// Sets whether new photos go to the shared library (#4181) instead of the
  /// account's home. A run going now sends to the other one, so it stops
  /// before its next chunk and another starts.
  Future<void> setToSharedLibrary(bool toSharedLibrary) async {
    final going = _current;
    if (going != null) _stopRequested = true;
    await _save(_settings.copyWith(toSharedLibrary: toSharedLibrary));
    await going;
    unawaited(run());
  }

  /// Names the folder this phone backs up to. Characters a folder name
  /// cannot hold are dropped, and an empty name is left as it was.
  Future<void> setPhoneName(String name) async {
    final cleaned = cleanPhoneName(name, fallback: _settings.phoneName);
    if (cleaned == _settings.phoneName) return;
    await _save(_settings.copyWith(phoneName: cleaned));
  }

  /// Asks [pick] which storage device the backup goes to. Throws when the
  /// storage devices cannot be listed. An account that is not an admin may
  /// write only on built-in storage, so it is not asked, and a drive chosen
  /// before #5140 goes back to built-in storage.
  Future<void> chooseDevice({required PhoneBackupDevicePicker pick}) async {
    final serial = !_isAdmin()
        ? ''
        : await _resolveSerial(pick: pick, chooseDevice: true);
    if (serial == null || serial == _settings.serial) return;
    await _save(_settings.copyWith(serial: serial));
    await _refreshDeviceName();
    unawaited(run());
  }

  /// Opens the phone's own picker for which photos the app may read, then
  /// reads the access again.
  Future<void> changeAllowedPhotos() async {
    await _chooseAllowedPhotos();
    _photoAccess = await _access();
    if (_photoAccess == PhoneBackupAccess.denied) _listed = null;
    _notify();
    unawaited(run());
  }

  /// [name] as a folder name: no path separators or control characters, no
  /// leading or trailing dots and spaces. [fallback] when nothing is left.
  static String cleanPhoneName(
    String name, {
    String fallback = PhoneBackupConfig.fallbackPhoneName,
  }) {
    final cleaned = name
        .replaceAll(RegExp(r'[/\\\x00-\x1f]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
    return cleaned.isEmpty ? fallback : cleaned;
  }

  /// Backs up whatever the Quark does not hold yet. Does nothing off iOS
  /// and Android, signed out, or with backup off. While a run is going,
  /// answers that run rather than starting a second. The run first waits, for
  /// a bounded time, until the app has settled how it reaches the Quark.
  ///
  /// [maxFiles] backs up only that many of the newest photos and videos the
  /// Quark does not hold, and [only] only those of the assets it names
  /// (#4166). Only a run through the whole library, with neither, is
  /// recorded in the ledger as a run.
  Future<void> run({int? maxFiles, Set<String>? only}) =>
      _runInternal(maxFiles: maxFiles, only: only);

  Future<void> _runInternal({
    int? maxFiles,
    Set<String>? only,
    bool fromWake = false,
  }) {
    if (_isGettingFromICloud || _isAwaitingHandOffs) _runAgain = true;
    return _current ??= _runUntilSettled(
      maxFiles,
      only,
      fromWake: fromWake,
    ).whenComplete(_onRunEnded);
  }

  Future<void> _runUntilSettled(
    int? maxFiles,
    Set<String>? only, {
    required bool fromWake,
  }) async {
    await _runOnce(maxFiles, only, fromWake: fromWake);
    while (_runAgain && !_stopRequested && !_disposed) {
      _runAgain = false;
      await _runOnce(null, null, fromWake: fromWake);
    }
    _runAgain = false;
  }

  Future<void> _runOnce(
    int? maxFiles,
    Set<String>? only, {
    bool fromWake = false,
  }) async {
    if (!_isSupported()) return;
    final signedIn = _account();
    if (signedIn == null) return;
    var account = signedIn;
    _running = true;
    _runningAccountKey = account.key;
    _stopRequested = false;
    var attemptedList = false;
    _notify();
    try {
      await _connectionSettled();
      _reachedDuringRun = false;
      // Whoever is signed in once the wait is over: a change of account
      // during it asked for a run too, and got this one.
      final settled = _account();
      if (settled == null) return;
      account = settled;
      _runningAccountKey = settled.key;
      await _run(
        settled,
        maxFiles: maxFiles,
        only: only,
        fromWake: fromWake,
        onListing: () => attemptedList = true,
      );
    } catch (e) {
      // Whatever it was, the ledger holds everything that landed, and the
      // next run carries on from there.
      debugPrint('[phone_backup_controller.dart] Run stopped: $e');
      if (_account()?.key == account.key) {
        _end(PhoneBackupPhase.interrupted);
      }
    } finally {
      _running = false;
      _runningAccountKey = null;
      _sending.clear();
      _notify();
    }
    if (!fromWake &&
        !attemptedList &&
        _settings.enabled &&
        _isCurrentAccount(account.key) &&
        _photoAccess != PhoneBackupAccess.denied) {
      unawaited(checkLibrary(reconcile: false));
    }
  }

  void _end(PhoneBackupPhase phase, {int? failed, DateTime? finishedAt}) {
    _status = PhoneBackupStatus(
      phase: phase,
      total: _status.total,
      backedUp: _status.backedUp,
      failed: failed ?? _status.failed,
      waitingOnICloud: _status.waitingOnICloud,
      isLowOnSpace: _status.isLowOnSpace,
      finishedAt: finishedAt ?? _ledger?.lastFinishedAt,
    );
    _notify();
  }

  void _progress(
    _Run run, {
    int backedUp = 0,
    int failed = 0,
    int waitingOnICloud = 0,
  }) {
    if (!_isCurrentAccount(run.account.key)) return;
    _status = PhoneBackupStatus(
      phase: PhoneBackupPhase.running,
      total: _status.total,
      backedUp: _status.backedUp + backedUp,
      failed: _status.failed + failed,
      waitingOnICloud: math.max(0, _status.waitingOnICloud + waitingOnICloud),
      gettingFromICloud: run.gettingFromICloud,
      isLowOnSpace: run.isLowOnSpace,
    );
    _notify();
  }

  Future<void> _run(
    PhoneBackupAccount account, {
    int? maxFiles,
    Set<String>? only,
    required bool fromWake,
    required VoidCallback onListing,
  }) async {
    final settings = await _loadSettings(account.key);
    if (_account()?.key != account.key) return;
    _settings = settings;
    if (!settings.enabled) {
      _status = PhoneBackupStatus(
        total: _status.total,
        backedUp: _status.backedUp,
        failed: _status.failed,
        waitingOnICloud: _status.waitingOnICloud,
        finishedAt: _status.finishedAt,
      );
      return;
    }
    if (settings.wifiOnly && !await _isOnWifi()) {
      if (_account()?.key != account.key) return;
      return _end(PhoneBackupPhase.waitingForWifi);
    }
    final access = await _access();
    if (_account()?.key != account.key) return;
    _photoAccess = access;
    if (_photoAccess == PhoneBackupAccess.denied) {
      _listed = null;
      return _end(PhoneBackupPhase.needsAccess);
    }
    // Asked every run, since an admin may have turned the library off or
    // moved it. No answer throws, which ends the run: guessing home would be
    // as wrong as guessing the library.
    final shared = settings.toSharedLibrary
        ? await _getSharedLibrary()
        : const SharedLibrary.off();
    if (_account()?.key != account.key) return;
    if (settings.toSharedLibrary) _sharedLibrary = shared;
    final serial = shared.enabled ? '' : settings.serial;
    if (serial == null) return _end(PhoneBackupPhase.needsDevice);
    if (!shared.enabled) {
      final devices = await _listDevices();
      if (_account()?.key != account.key) return;
      final device = devices
          .where((device) => device.serial == serial && device.isEnabled)
          .firstOrNull;
      // Built-in storage has an empty serial and is always there, listed or
      // not; a drive has to be plugged in and enabled.
      if (device == null && serial.isNotEmpty) {
        return _end(PhoneBackupPhase.needsDevice);
      }
      _deviceName = device?.name ?? _deviceName;
    }

    await _openFor(account.key);
    if (!_isCurrentAccount(account.key)) return;
    final ledger = _ledger;
    final sessions = _sessions;
    if (ledger == null || sessions == null) return;
    final partial = only != null || maxFiles != null;
    final run = _Run(
      account: account,
      settings: settings,
      serial: serial,
      sharedRoot: shared.path,
      ledger: ledger,
      sessions: sessions..pruneStale(now: _now()),
      partial: partial,
      handOffMinBytes: fromWake ? _handOffMinBytes : _openHandOffMinBytes,
      // A short wake downloads nothing, so it has nothing new to say.
      isLowOnSpace: maxFiles != null && _status.isLowOnSpace,
    );

    await _collectHandOffs(run);
    await _cancelSharedHandOffs(run);
    if (!_isCurrentAccount(account.key)) return;
    final handedOff = {for (final id in run.inFlight.keys) _assetOf(id)};
    _handedOff
      ..clear()
      ..addAll(handedOff);
    onListing();
    final assets = await _listAssets();
    if (!_isCurrentAccount(account.key)) return;
    _listed = assets;
    _libraryError = null;
    if (!partial) {
      try {
        await _reconcileLedger(account.key, run.ledger, assets);
        if (!_isCurrentAccount(account.key)) return;
        _quarkUnverified = false;
      } catch (e) {
        debugPrint('[phone_backup_controller.dart] Reconcile failed: $e');
        if (!_isCurrentAccount(account.key)) return;
        _quarkUnverified = true;
        run.unreachable = true;
        run.stopped = true;
      }
    }
    var pending = [
      for (final asset in assets)
        if (!(only == null
                ? _isRecorded(run.ledger, asset)
                : _isBackedUp(run.ledger, asset)) &&
            !handedOff.contains(asset.id))
          asset,
    ];
    if (only != null) {
      pending = [
        for (final asset in pending)
          if (only.contains(asset.id)) asset,
      ];
    }
    if (maxFiles != null) {
      pending = (pending..sort((a, b) => b.created.compareTo(a.created)))
          .take(maxFiles)
          .toList();
    }
    final previousWaitingOnICloud = _status.waitingOnICloud > 0
        ? _status.waitingOnICloud
        : run.ledger.lastRun?.waitingOnICloud ?? 0;
    _status = PhoneBackupStatus(
      phase: PhoneBackupPhase.running,
      total: assets.length,
      backedUp: [
        for (final asset in assets)
          if (_isBackedUp(run.ledger, asset)) asset,
      ].length,
      waitingOnICloud: partial ? previousWaitingOnICloud : 0,
      isLowOnSpace: run.isLowOnSpace,
    );
    _notify();

    // Hash until a known-hashes request is full, settle that batch, and go
    // on. A library hashed all at once would hold the first upload back
    // until the last video was read.
    var batch = <_Hashed>[];
    var hashes = 0;
    for (final asset in pending) {
      if (_shouldStop(run)) break;
      final hashed = await _hash(run, asset);
      if (hashed == null) continue;
      batch.add(hashed);
      hashes += hashed.files.length;
      if (hashes >= PhoneBackupConfig.knownHashesBatchSize) {
        await _settle(run, batch);
        batch = [];
        hashes = 0;
      }
    }
    if (!_shouldStop(run)) await _settle(run, batch);
    await _awaitHandOffs(run);
    if (!_shouldStop(run)) await _backfillDates(run, assets);
    if (!_shouldStop(run) && maxFiles == null) await _getFromICloud(run);
    if (!_isCurrentAccount(account.key)) return;
    final stoppedPhase = run.leftWifi
        ? PhoneBackupPhase.waitingForWifi
        : run.unreachable || _shouldStop(run)
        ? PhoneBackupPhase.interrupted
        : null;
    final failedCount = failures.length;
    if (!partial) {
      final phase = stoppedPhase ?? PhoneBackupPhase.finished;
      await run.ledger.recordRun(
        PhoneBackupRun(
          at: _now(),
          finished: phase == PhoneBackupPhase.finished,
          total: _status.total,
          backedUp: _status.backedUp,
          waitingOnICloud: _status.waitingOnICloud,
        ),
      );
      if (!_isCurrentAccount(account.key)) return;
      _end(
        phase,
        failed: failedCount,
        finishedAt: phase == PhoneBackupPhase.finished
            ? _now()
            : run.ledger.lastFinishedAt,
      );
      return;
    }
    final lastFinishedAt = run.ledger.lastFinishedAt;
    final remaining = _status.total - _status.backedUp;
    final phase =
        stoppedPhase ??
        (failedCount > 0 || (lastFinishedAt != null && remaining == 0)
            ? PhoneBackupPhase.finished
            : PhoneBackupPhase.idle);
    // Counted from the ledger, so failures a retry left alone still count.
    _end(phase, failed: failedCount, finishedAt: lastFinishedAt);
  }

  /// Records that [asset] could not be backed up, and counts it.
  Future<void> _fail(
    _Run run,
    PhoneBackupAsset asset,
    PhoneBackupFailureReason reason, {
    String name = '',
  }) async {
    run.failed.add(asset.id);
    _progress(run, failed: 1);
    await run.ledger.recordFailure(
      PhoneBackupFailure(
        assetId: asset.id,
        reason: reason,
        at: _now(),
        name: name,
      ),
    );
  }

  /// Records what the phone's background uploader has finished, and keeps
  /// [_Run.inFlight] to what it is still sending, which the run leaves
  /// alone.
  ///
  /// A file enters the ledger only when the Quark's answer says it landed
  /// with the hash the phone read (#4160). Anything else is backed up again
  /// by a later run: from the offset the Quark holds when the request never
  /// got an answer, from the start when the Quark ended the session.
  Future<void> _collectHandOffs(_Run run) async {
    if (!_background.canHandOff) return;
    // What is handed over while the phone answers is not in its answer.
    final before = {...run.inFlight.keys};
    final handOffs = await _background.takeHandOffs();
    run.inFlight.removeWhere(
      (id, _) => before.contains(id) && !handOffs.inFlight.contains(id),
    );
    for (final id in handOffs.inFlight) {
      // Sessions this phone no longer knows count as large, to be safe.
      run.inFlight[id] ??= run.sessions.read(id)?.totalSize ?? _handOffMinBytes;
    }
    for (final result in handOffs.finished) {
      final entry = PhoneBackupLedgerEntry.fromJson(result.tag);
      // Another account's: its own runs find the file through known-hashes.
      if (entry == null || result.tag['account'] != run.account.key) continue;
      switch (result.statusCode) {
        case 200:
          final accepted = _acceptedFrom(result.body);
          if (accepted == null || !accepted.complete) continue;
          run.sessions.remove(result.id);
          if (accepted.sha256 != entry.sha256) {
            debugPrint(
              '[phone_backup_controller.dart] ${entry.assetId} landed '
              'without the hash it was sent with',
            );
            continue;
          }
          final path = accepted.path ?? '';
          await run.ledger.record(
            PhoneBackupLedgerEntry(
              assetId: entry.assetId,
              part: entry.part,
              modified: entry.modified,
              size: entry.size,
              sha256: entry.sha256,
              path: path,
              serial: path.isEmpty ? null : entry.serial,
              created: entry.created,
            ),
          );
          if (run.ownHandOffs.contains(result.id)) {
            run.settled[entry.sha256] = path;
            _progress(run, backedUp: 1);
          }
        case 404 || 422:
          // The Quark ended the session.
          run.sessions.remove(result.id);
      }
    }
  }

  /// Ends what the phone is still sending to the shared library, once this
  /// account has said that its photos don't go there. With its session gone
  /// the upload can't land, and a later run sends it home.
  Future<void> _cancelSharedHandOffs(_Run run) async {
    if (run.settings.toSharedLibrary) return;
    for (final id in run.inFlight.keys.where((id) => id.contains(_toShared))) {
      final session = run.sessions.read(id);
      if (session != null) await _client.deleteSession(session.sessionId);
    }
  }

  /// The asset the file handed over as [id] belongs to, and its hash: [id] is
  /// the key [_uploadAsset] gives the file's session.
  static String _assetOf(String id) => id.split('|').first;

  static String? _hashOf(String id) => id.split('|').elementAtOrNull(3);

  /// Takes a place with the background uploader for a file of [size] bytes
  /// under [id], and answers whether there was one. A full uploader is asked
  /// first what it has finished, at most every [_handOffCheckEvery].
  Future<bool> _reserveHandOff(_Run run, String id, int size) async {
    bool hasRoom() =>
        run.inFlight.length < PhoneBackupConfig.maxHandOffs &&
        (size < _handOffMinBytes ||
            run.inFlight.values.where((s) => s >= _handOffMinBytes).length <
                PhoneBackupConfig.maxLargeHandOffs);
    if (!hasRoom()) {
      final last = run.lastHandOffCheck;
      if (last == null || last.elapsed >= _handOffCheckEvery) {
        run.lastHandOffCheck = Stopwatch()..start();
        await _collectHandOffs(run);
      }
      if (!hasRoom()) return false;
    }
    run.inFlight[id] = size;
    return true;
  }

  /// With the app open, waits for the ordinary photos this run handed over,
  /// so they show as backed up without another run (#5568). Gives up once
  /// nothing has finished for a while, and for a new run asked for meanwhile.
  /// Large files are left to the next run, as they can take hours.
  ///
  /// A copy of a photo that was being sent is settled here too: once those
  /// bytes landed it is recorded, and if they did not it is sent.
  Future<void> _awaitHandOffs(_Run run) async {
    bool isWaiting() => run.ownHandOffs.any(
      (id) => (run.inFlight[id] ?? _handOffMinBytes) < _handOffMinBytes,
    );
    if (!isWaiting() && run.copies.isEmpty) return;
    _isAwaitingHandOffs = true;
    try {
      var idle = 0;
      while (isWaiting() &&
          !_shouldStop(run) &&
          !_runAgain &&
          idle < PhoneBackupConfig.maxIdleHandOffChecks) {
        await Future<void>.delayed(_handOffCheckEvery);
        final before = run.inFlight.length;
        await _collectHandOffs(run);
        idle = run.inFlight.length < before ? 0 : idle + 1;
      }
      if (!_isCurrentAccount(run.account.key)) return;
      _handedOff.removeWhere(
        (id) => !run.inFlight.keys.any((key) => _assetOf(key) == id),
      );
      for (final copy in run.copies) {
        if (_shouldStop(run) || _runAgain) break;
        await _uploadAsset(run, copy);
      }
    } finally {
      _isAwaitingHandOffs = false;
    }
  }

  /// Marks the key of a session that lands in the shared library (#4181), so
  /// an upload cut off on its way to one place is never finished in the
  /// other.
  static const _toShared = '|shared:';

  static ChunkAccepted? _acceptedFrom(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic>
          ? ChunkAccepted.fromJson(decoded)
          : null;
    } on FormatException {
      return null;
    }
  }

  /// Whether the Quark currently holds every file of [asset] as it is now.
  /// Excludes entries marked removed on the Quark (#4736).
  static bool _isBackedUp(PhoneBackupLedger ledger, PhoneBackupAsset asset) =>
      ledger.holding(asset) != null;

  /// Whether the ledger already has entries for every file of [asset] as it is
  /// now, including entries marked removed on the Quark (#4736) so automatic
  /// backup runs do not re-upload files the user deleted on the Quark.
  static bool _isRecorded(PhoneBackupLedger ledger, PhoneBackupAsset asset) =>
      ledger.recorded(asset) != null;

  /// Whether any currently relevant part of [asset] was previously backed up
  /// and subsequently marked missing on the Quark (#4736).
  static bool _isRemovedOnQuark(
    PhoneBackupLedger ledger,
    PhoneBackupAsset asset,
  ) {
    bool removed(String part) {
      final entry = ledger.entry(asset.id, part);
      return entry != null &&
          entry.modified == asset.modified &&
          entry.removedOnQuark;
    }

    return removed(PhoneBackupFile.mainPart) ||
        (asset.isLivePhoto && removed(PhoneBackupFile.livePart));
  }

  /// Reconciles every current ledger entry matching [assets] against the Quark's
  /// `known-hashes`, marking missing hashes [removedOnQuark] and clearing the
  /// flag if a restored hash reappears (#4736, #3701). Hashes on unplugged USB
  /// drives (`unavailable`) and hashes absent while the server index is still
  /// running (`!indexComplete`) are never falsely marked deleted. Throws on
  /// network/API failure before mutating any ledger entries.
  Future<void> _reconcileLedger(
    String accountKey,
    PhoneBackupLedger ledger,
    List<PhoneBackupAsset> assets, {
    void Function(int checked, int total)? onProgress,
  }) async {
    final current = <PhoneBackupLedgerEntry>[
      for (final asset in assets)
        for (final part in [
          PhoneBackupFile.mainPart,
          if (asset.isLivePhoto) PhoneBackupFile.livePart,
        ])
          if (ledger.entry(asset.id, part) case final entry?
              when entry.modified == asset.modified)
            entry,
    ];
    if (current.isEmpty) return;
    final res = await PhotoHashesService.knownHashesStatusBatched(
      [for (final entry in current) entry.sha256],
      knownHashesStatus: _knownHashesStatus,
      onProgress: onProgress,
    );
    if (!_isCurrentAccount(accountKey)) return;
    _indexComplete = res.indexComplete;
    _hasUnavailableDrive = res.unavailable.isNotEmpty;
    _lastHashEpoch = res.hashEpoch;
    for (final entry in current) {
      if (res.known.contains(entry.sha256)) {
        if (entry.removedOnQuark) {
          await ledger.record(entry.withRemovedOnQuark(false));
          if (!_isCurrentAccount(accountKey)) return;
        }
        continue;
      }
      if (res.unavailable.contains(entry.sha256) || !res.indexComplete) {
        continue;
      }
      if (!entry.removedOnQuark) {
        await ledger.record(entry.withRemovedOnQuark(true));
        if (!_isCurrentAccount(accountKey)) return;
      }
    }
  }

  /// Whether [run] should take no more work: the Quark stopped answering,
  /// the phone left Wi-Fi, the phone took back a background wake's time,
  /// backup was turned off, the account signed out or changed, or the
  /// controller is gone.
  bool _shouldStop(_Run run) =>
      _disposed ||
      _stopRequested ||
      run.stopped ||
      !_settings.enabled ||
      _account()?.key != run.account.key;

  /// Hashes the files of [asset] the ledger does not hold. Null when there
  /// is nothing to send: the original is only in iCloud, or unreadable.
  Future<_Hashed?> _hash(_Run run, PhoneBackupAsset asset) async {
    final opened = await _openAsset(asset);
    if (!_isCurrentAccount(run.account.key)) {
      if (opened is PhoneBackupFiles) await opened.release();
      return null;
    }
    final wasInICloud = _inICloud.remove(asset.id);
    switch (opened) {
      case PhoneBackupInICloud():
        _inICloud.add(asset.id);
        run.inICloud.add(asset);
        if (!run.partial || !wasInICloud) {
          _progress(run, waitingOnICloud: 1);
        }
        return null;
      case PhoneBackupUnreadable():
        if (run.partial && wasInICloud) _progress(run, waitingOnICloud: -1);
        await _fail(run, asset, PhoneBackupFailureReason.unreadable);
        return null;
      case PhoneBackupFiles():
        if (run.partial && wasInICloud) _progress(run, waitingOnICloud: -1);
        try {
          return await _hashFiles(run, asset, opened);
        } finally {
          await opened.release();
        }
    }
  }

  /// Hashes those of the [opened] files of [asset] the ledger does not hold.
  /// Null when one of them cannot be backed up, which is then recorded.
  Future<_Hashed?> _hashFiles(
    _Run run,
    PhoneBackupAsset asset,
    PhoneBackupFiles opened,
  ) async {
    final name = opened.files.firstOrNull?.name ?? '';
    try {
      final files = <String, _HashedFile>{};
      for (final file in opened.files) {
        final existing = run.ledger.entry(asset.id, file.part);
        if (existing != null &&
            existing.modified == asset.modified &&
            !existing.removedOnQuark) {
          continue;
        }
        // The upload protocol has no chunk to send for an empty file.
        if (file.source.size <= 0) {
          await _fail(run, asset, PhoneBackupFailureReason.empty, name: name);
          return null;
        }
        files[file.part] = (size: file.source.size, sha256: await file.hash());
      }
      return _Hashed(asset, files);
    } catch (e) {
      debugPrint('[phone_backup_controller.dart] Cannot hash: $e');
      await _fail(run, asset, PhoneBackupFailureReason.unreadable, name: name);
      return null;
    }
  }

  /// Backs up the originals [run] found only in iCloud (#5570), newest first,
  /// [PhoneBackupConfig.maxICloudDownloads] at a time. Those that failed
  /// before go last, so a few that never download cannot hold up the rest.
  ///
  /// Stops early, leaving the rest in iCloud, when the run stops, the phone is
  /// low on space, iCloud keeps failing, or another run was asked for.
  Future<void> _getFromICloud(_Run run) async {
    if (run.inICloud.isEmpty) return;
    final failedBefore = {
      for (final failure in run.ledger.failures) failure.assetId,
    };
    List<PhoneBackupAsset> newestFirst(bool failed) => [
      for (final asset in run.inICloud)
        if (failedBefore.contains(asset.id) == failed) asset,
    ]..sort((a, b) => b.created.compareTo(a.created));
    final queue = [...newestFirst(false), ...newestFirst(true)];

    var next = 0;
    Future<void> worker() async {
      while (next < queue.length &&
          !_shouldStop(run) &&
          !_runAgain &&
          !run.isLowOnSpace &&
          run.consecutiveDownloadFailures <
              PhoneBackupConfig.maxConsecutiveDownloadFailures) {
        await _backUpFromICloud(run, queue[next++]);
      }
    }

    _isGettingFromICloud = true;
    run.gettingFromICloud = queue.length;
    _progress(run);
    try {
      await Future.wait([
        for (var i = 0; i < PhoneBackupConfig.maxICloudDownloads; i++) worker(),
      ]);
    } finally {
      _isGettingFromICloud = false;
      run.gettingFromICloud = 0;
      _progress(run);
    }
  }

  /// Downloads [asset], uploads it if the Quark does not know it, and deletes
  /// the temporary copy whatever happened. An asset neither backed up nor
  /// failed is still waiting on iCloud.
  Future<void> _backUpFromICloud(_Run run, PhoneBackupAsset asset) async {
    final download = await _download(run, asset);
    try {
      if (!_isCurrentAccount(run.account.key)) return;
      switch (download) {
        case PhoneBackupDownloaded(:final files):
          run.consecutiveDownloadFailures = 0;
          final hashed = await _hashFiles(run, asset, files);
          if (hashed != null && !_shouldStop(run)) {
            await _settle(run, [
              _Hashed(asset, hashed.files, downloaded: files),
            ]);
          }
        case PhoneBackupDownloadFailed():
          run.consecutiveDownloadFailures++;
          await _fail(run, asset, PhoneBackupFailureReason.notDownloaded);
        case PhoneBackupDownloadNoSpace():
          run.isLowOnSpace = true;
        case PhoneBackupDownloadCanceled():
          break;
      }
    } finally {
      if (download is PhoneBackupDownloaded) await download.files.release();
    }
    if (!_isCurrentAccount(run.account.key)) return;
    run.gettingFromICloud--;
    final isSettled =
        run.failed.contains(asset.id) ||
        _handedOff.contains(asset.id) ||
        _isBackedUp(run.ledger, asset);
    if (isSettled) _inICloud.remove(asset.id);
    _progress(run, waitingOnICloud: isSettled ? -1 : 0);
  }

  /// Downloads [asset] from iCloud, canceling once the run stops or, with
  /// Wi-Fi only on, the phone leaves Wi-Fi. That ends the run.
  Future<PhoneBackupDownload> _download(
    _Run run,
    PhoneBackupAsset asset,
  ) async {
    final canceled = Completer<void>();
    Future<void> check() async {
      try {
        await _ensureCanSend(run);
      } on _Unreachable {
        run.stopped = true;
        if (!canceled.isCompleted) canceled.complete();
      }
    }

    await check();
    if (canceled.isCompleted) return const PhoneBackupDownloadCanceled();
    final watch = Timer.periodic(_iCloudCheckEvery, (_) => unawaited(check()));
    try {
      return await _downloadAsset(asset, canceled: canceled.future);
    } finally {
      watch.cancel();
    }
  }

  /// Asks the Quark which of [batch]'s hashes it knows, records those as
  /// backed up, and uploads the rest, [PhoneBackupConfig.maxConcurrentUploads]
  /// at a time.
  Future<void> _settle(_Run run, List<_Hashed> batch) async {
    if (batch.isEmpty) return;
    final asked = {
      for (final hashed in batch)
        for (final file in hashed.files.values) file.sha256,
    }.toList();
    final Set<String> known;
    try {
      known = await _knownHashes(asked);
    } catch (e) {
      debugPrint('[phone_backup_controller.dart] known-hashes failed: $e');
      run.unreachable = true;
      run.stopped = true;
      return;
    }

    final queue = <_Hashed>[];
    for (final hashed in batch) {
      for (final MapEntry(key: part, value: file) in hashed.files.entries) {
        if (!known.contains(file.sha256)) continue;
        await run.ledger.record(_entry(hashed.asset, part, file, path: ''));
        run.settled[file.sha256] = '';
      }
      if (hashed.files.values.every((f) => known.contains(f.sha256))) {
        _progress(run, backedUp: 1);
      } else {
        queue.add(hashed);
      }
    }

    var next = 0;
    Future<void> worker() async {
      while (next < queue.length && !_shouldStop(run)) {
        await _uploadAsset(run, queue[next++]);
      }
    }

    await Future.wait([
      for (var i = 0; i < PhoneBackupConfig.maxConcurrentUploads; i++) worker(),
    ]);
  }

  static PhoneBackupLedgerEntry _entry(
    PhoneBackupAsset asset,
    String part,
    _HashedFile file, {
    required String path,
    String? serial,
  }) => PhoneBackupLedgerEntry(
    assetId: asset.id,
    part: part,
    modified: asset.modified,
    size: file.size,
    sha256: file.sha256,
    path: path,
    serial: serial,
    created: asset.created,
  );

  /// Uploads the files of [hashed] the Quark does not hold, and counts the
  /// asset as backed up, failed, or left for the next run.
  Future<void> _uploadAsset(_Run run, _Hashed hashed) async {
    final asset = hashed.asset;
    final opened = hashed.downloaded ?? await _openAsset(asset);
    if (opened is! PhoneBackupFiles) {
      await _fail(run, asset, PhoneBackupFailureReason.unreadable);
      return;
    }
    if (_isCurrentAccount(run.account.key)) {
      _sending.add(asset.id);
      _notify();
    }
    try {
      // The name the still landed under, which its Live Photo video takes
      // too so the Quark pairs them, whatever a name collision did to it.
      String? landedBase;
      // A Live Photo sending both files names them as a group, and the Quark
      // lands them under one number (#4212). The video is sent under the
      // still's name with its own extension.
      final group = _livePhotoGroup(asset, opened.files, hashed);
      for (final file in opened.files) {
        final expected = hashed.files[file.part];
        if (expected == null) {
          // Backed up by an earlier run, which is where its name comes from.
          if (file.part == PhoneBackupFile.mainPart) {
            landedBase = _baseName(
              run.ledger.entry(asset.id, file.part)?.path ?? '',
            );
          }
          continue;
        }
        // The other worker may be sending these same bytes for a second
        // copy of the photo. Wait for it rather than sending them twice.
        for (
          var other = run.sending[expected.sha256];
          other != null;
          other = run.sending[expected.sha256]
        ) {
          await other;
        }
        var path = run.settled[expected.sha256];
        if (path == null) {
          // The phone's uploader is sending these same bytes for another
          // copy, handed over by this run or an earlier one.
          if (run.inFlight.keys.any((id) => _hashOf(id) == expected.sha256)) {
            throw const _CopyInFlight();
          }
          // Edited between the hash and now: the next run hashes it again.
          if (file.source.size != expected.size) {
            throw const _FileFailed(
              PhoneBackupFailureReason.changed,
              'changed while backing up',
            );
          }
          final sent = Completer<void>();
          run.sending[expected.sha256] = sent.future;
          try {
            path = await _uploadFile(
              run,
              handOff: _canHandOff(run, asset, file) ? (asset, file) : null,
              source: file.source,
              fileName: switch (file.part) {
                PhoneBackupFile.livePart when group != null => group.names.last,
                PhoneBackupFile.livePart when landedBase != null =>
                  '$landedBase${_extension(file.name)}',
                _ => file.name,
              },
              group: group,
              rootDir: _rootDir(run, asset),
              fileKey:
                  '${asset.id}|${file.part}|'
                  '${asset.modified.millisecondsSinceEpoch}|${expected.sha256}'
                  '${run.sharedRoot == null ? '' : '$_toShared${run.sharedRoot}'}',
              expected: expected,
            );
            run.settled[expected.sha256] = path;
          } finally {
            run.sending.remove(expected.sha256);
            sent.complete();
          }
        }
        // Recorded only now that the Quark holds these bytes: it accepted
        // them, it knew the hash, or this run sent another copy of them.
        final entry = _entry(
          asset,
          file.part,
          expected,
          path: path,
          serial: path.isEmpty ? null : run.serial,
        );
        await run.ledger.record(entry);
        await _date(run, asset, entry);
        if (file.part == PhoneBackupFile.mainPart) {
          landedBase = _baseName(path);
        }
      }
      run.consecutiveUnreachable = 0;
      _progress(run, backedUp: 1);
    } on _HandedOff {
      // The phone's uploader has it now; a later run records where it landed.
      run.consecutiveUnreachable = 0;
      if (_isCurrentAccount(run.account.key)) _handedOff.add(asset.id);
    } on _CopyInFlight {
      // Settled once the other copy has landed, at the latest by a later run.
      run.consecutiveUnreachable = 0;
      if (!run.copies.contains(hashed) && hashed.downloaded == null) {
        run.copies.add(hashed);
      }
    } on _Unreachable catch (e) {
      debugPrint('[phone_backup_controller.dart] ${asset.id} left: $e');
      run.unreachable = true;
      run.consecutiveUnreachable++;
      if (e.fatal ||
          run.consecutiveUnreachable >=
              PhoneBackupConfig.maxConsecutiveUnreachable) {
        run.stopped = true;
      }
    } on _FileFailed catch (e) {
      debugPrint('[phone_backup_controller.dart] ${asset.id} failed: $e');
      run.consecutiveUnreachable = 0;
      await _fail(
        run,
        asset,
        e.reason,
        name: opened.files.firstOrNull?.name ?? '',
      );
    } finally {
      if (_isCurrentAccount(run.account.key)) {
        _sending.remove(asset.id);
        _notify();
      }
      if (hashed.downloaded == null) await opened.release();
    }
  }

  /// Gives the file [entry] records the date [asset] was taken as its
  /// modification time on the Quark (#4170), and records it as dated.
  ///
  /// Never fails the upload. A refusal for this one file (400, 403, 404) is
  /// logged and the file is tried again by the next run. Anything else says
  /// the Quark cannot date files now (it is unreachable, too old to have
  /// the endpoint, or its device cannot keep the time), so [run] dates
  /// nothing more and the next run tries again.
  Future<void> _date(
    _Run run,
    PhoneBackupAsset asset,
    PhoneBackupLedgerEntry entry,
  ) async {
    if (entry.dated || entry.path.isEmpty) return;
    final serial = entry.serial ?? run.settings.serial ?? '';
    final key = '$serial:${entry.path}';
    final existing = run.dateAttempts[key];
    if (existing != null) {
      if (await existing) {
        await run.ledger.record(entry.asDated());
      }
      return;
    }
    if (run.datingStopped) return;
    final attempt = Completer<bool>();
    run.dateAttempts[key] = attempt.future;
    var ok = false;
    try {
      await _setModifiedTime(
        entry.path,
        serial: serialOrNull(serial),
        modifiedAt: asset.created,
      );
      ok = true;
    } catch (e) {
      final oneFile =
          e is ApiException &&
          e is! DriveNotConnected &&
          const {400, 403, 404}.contains(e.statusCode);
      debugPrint(
        '[phone_backup_controller.dart] '
        '${oneFile ? 'Cannot date ${entry.path}' : 'Dating stopped'}: $e',
      );
      if (!oneFile) run.datingStopped = true;
    } finally {
      attempt.complete(ok);
    }
    if (ok) {
      await run.ledger.record(entry.asDated());
    }
  }

  /// Dates every file the ledger holds that has not been dated yet: one
  /// whose dating failed, one the background uploader sent, or one backed up
  /// before files were dated at all. An asset gone from [assets] has no
  /// capture date to give, one edited since has a newer entry coming, and
  /// one recorded on a drive the backup no longer goes to waits until it
  /// does again. Built-in storage comes first: it is always there, while a
  /// drive that isn't stops the dating.
  Future<void> _backfillDates(_Run run, List<PhoneBackupAsset> assets) async {
    final byId = {for (final asset in assets) asset.id: asset};
    final undated = [
      for (final entry in run.ledger.all)
        if (!entry.dated &&
            !entry.removedOnQuark &&
            entry.path.isNotEmpty &&
            ((entry.serial ?? '').isEmpty ||
                entry.serial == run.settings.serial))
          entry,
    ]..sort((a, b) => (a.serial == '' ? 0 : 1) - (b.serial == '' ? 0 : 1));
    for (final entry in undated) {
      if (_shouldStop(run) || run.datingStopped) return;
      final asset = byId[entry.assetId];
      if (asset == null || asset.modified != entry.modified) continue;
      await _date(run, asset, entry);
    }
  }

  /// Whether [file] goes to the phone's background uploader rather than
  /// through the app (#4164, #5568): one the app holds a copy of, large
  /// enough for [run], on a phone that has one. Never a Live Photo's, whose
  /// video has to take the name its still landed under.
  bool _canHandOff(_Run run, PhoneBackupAsset asset, PhoneBackupFile file) =>
      _background.canHandOff &&
      !asset.isLivePhoto &&
      file.path != null &&
      file.source.size >= run.handOffMinBytes;

  /// `<home>/Phone backup/<phone name>/<YYYY>/<MM>`, from when the photo
  /// was taken. The shared library takes the home's place in a run that
  /// sends to it (#4181).
  static String _rootDir(_Run run, PhoneBackupAsset asset) {
    final year = asset.created.year.toString().padLeft(4, '0');
    final month = asset.created.month.toString().padLeft(2, '0');
    final phone = cleanPhoneName(run.settings.phoneName);
    return toRootDir(
      '${run.sharedRoot ?? run.account.home}/'
      '${PhoneBackupConfig.folderName}/$phone/$year/$month',
    );
  }

  /// The group a Live Photo's still and video upload in when this run sends
  /// both: the asset's id and the two names, the video's taking the still's
  /// stem. Null for any other asset, and for a Live Photo whose still an
  /// earlier run sent, whose video follows the name it landed under.
  static _UploadGroup? _livePhotoGroup(
    PhoneBackupAsset asset,
    List<PhoneBackupFile> files,
    _Hashed hashed,
  ) {
    if (!asset.isLivePhoto ||
        !hashed.files.containsKey(PhoneBackupFile.mainPart) ||
        !hashed.files.containsKey(PhoneBackupFile.livePart)) {
      return null;
    }
    String? nameOf(String part) =>
        files.where((f) => f.part == part).firstOrNull?.name;
    final still = nameOf(PhoneBackupFile.mainPart);
    final video = nameOf(PhoneBackupFile.livePart);
    if (still == null || video == null) return null;
    final stem = still.substring(0, still.length - _extension(still).length);
    return (
      id: 'live:${asset.id}',
      names: [still, '$stem${_extension(video)}'],
    );
  }

  /// The file name at the end of [path] without its extension, null for an
  /// empty path.
  static String? _baseName(String path) {
    if (path.isEmpty) return null;
    final name = path.split('/').last;
    return name.substring(0, name.length - _extension(name).length);
  }

  /// The extension of [name] with its dot, empty when it has none.
  static String _extension(String name) {
    final dot = name.lastIndexOf('.');
    return dot <= 0 ? '' : name.substring(dot);
  }

  /// Sends one file and answers where it landed. A checksum mismatch sends
  /// it once more before giving up.
  Future<String> _uploadFile(
    _Run run, {
    required _HandOff? handOff,
    required UploadChunkSource source,
    required String fileName,
    required String rootDir,
    required String fileKey,
    required _HashedFile expected,
    _UploadGroup? group,
  }) async {
    for (var mismatches = 0; ; mismatches++) {
      try {
        return await _uploadVerified(
          run,
          handOff: handOff,
          source: source,
          fileName: fileName,
          rootDir: rootDir,
          fileKey: fileKey,
          expected: expected,
          group: group,
        );
      } on _ChecksumMismatch {
        if (mismatches >= PhoneBackupConfig.checksumRetries) {
          throw const _FileFailed(
            PhoneBackupFailureReason.mismatch,
            'checksum mismatch',
          );
        }
      }
    }
  }

  /// Sends one file through a session, resuming the one an earlier run left
  /// open, and opening another when the Quark has forgotten it.
  ///
  /// With [handOff], the file goes to the phone's background uploader when
  /// it takes it, and [_HandedOff] is thrown. A Quark that already holds the
  /// file under its name answers with it, and nothing is sent (#4212).
  Future<String> _uploadVerified(
    _Run run, {
    required _HandOff? handOff,
    required UploadChunkSource source,
    required String fileName,
    required String rootDir,
    required String fileKey,
    required _HashedFile expected,
    _UploadGroup? group,
  }) async {
    final total = expected.size;
    for (
      var attempt = 1;
      attempt <= PhoneBackupConfig.maxSessionAttempts;
      attempt++
    ) {
      await _ensureCanSend(run);
      var record = await _guard(
        () => _resume(run, fileKey: fileKey, total: total),
      );
      if (record == null) {
        final session = await _guard(
          () => _client.createSession(
            rootDir: rootDir,
            fileName: fileName,
            totalSize: total,
            serial: serialOrNull(run.serial),
            // A name already taken gets a numbered one, never an overwrite.
            conflict: UploadConflictChoice.keepBoth,
            sha256: expected.sha256,
            group: group?.id,
            groupNames: group?.names,
          ),
        );
        if (session.existing) return session.path ?? '';
        record = UploadSessionRecord(
          fileKey: fileKey,
          sessionId: session.sessionId,
          offset: session.offset,
          totalSize: total,
          fileName: fileName,
          createdAt: _now(),
        );
      }
      run.sessions.write(record);
      if (handOff != null && await _reserveHandOff(run, fileKey, total)) {
        final isTaken = await _background.handOff(
          id: fileKey,
          sessionId: record.sessionId,
          path: handOff.$2.path!,
          offset: record.offset,
          total: total,
          wifiOnly: _settings.wifiOnly,
          minFreeBytes: total < _handOffMinBytes
              ? PhoneBackupConfig.handOffMinFreeBytes
              : 0,
          tag: {
            ..._entry(
              handOff.$1,
              handOff.$2.part,
              expected,
              path: '',
              serial: run.serial,
            ).toJson(),
            'account': run.account.key,
          },
        );
        if (isTaken) {
          run.ownHandOffs.add(fileKey);
          throw const _HandedOff();
        }
        run.inFlight.remove(fileKey);
      }
      final accepted = await _sendChunks(run, record, source);
      run.sessions.remove(fileKey);
      if (accepted == null) continue;
      // The Quark says which hash it verified. Anything else is not the
      // file this phone holds.
      final verified = accepted.sha256;
      if (verified != null && verified != expected.sha256) {
        throw const _FileFailed(
          PhoneBackupFailureReason.mismatch,
          'the Quark verified a different hash',
        );
      }
      return accepted.path ?? '';
    }
    throw const _FileFailed(
      PhoneBackupFailureReason.expired,
      'the upload session kept expiring',
    );
  }

  /// The session stored for [fileKey], at the offset the Quark says it has
  /// reached. Null when there is none to resume.
  Future<UploadSessionRecord?> _resume(
    _Run run, {
    required String fileKey,
    required int total,
  }) async {
    final record = run.sessions.read(fileKey);
    if (record == null) return null;
    final status = await _client.getSession(record.sessionId);
    if (status == null || status.totalSize != total) {
      run.sessions.remove(fileKey);
      if (status != null) unawaited(_client.deleteSession(record.sessionId));
      return null;
    }
    return record.copyWith(offset: status.offset);
  }

  /// Refuses to send when the run is stopping or Wi-Fi only is on and the
  /// phone has left Wi-Fi (#4734). Sessions stay in the store so the next run
  /// on Wi-Fi resumes them.
  Future<void> _ensureCanSend(_Run run) async {
    if (_shouldStop(run)) throw const _Unreachable('the run is stopping');
    if (_settings.wifiOnly && !await _isOnWifi()) {
      run.leftWifi = true;
      throw const _Unreachable('left Wi-Fi', fatal: true);
    }
  }

  /// Sends [source] from [record]'s offset to the end. Answers the last
  /// chunk's reply once the Quark has the file in place, null when the
  /// session is gone and another has to be opened.
  ///
  /// When the Quark cannot be reached the session is left in the store, so
  /// the next run resumes it.
  Future<ChunkAccepted?> _sendChunks(
    _Run run,
    UploadSessionRecord record,
    UploadChunkSource source,
  ) async {
    final total = record.totalSize;
    var offset = record.offset;
    var stalledResyncs = 0;
    while (true) {
      // Every byte staged but no commit: the Quark commits again when the
      // last chunk is replayed.
      final start = offset < total
          ? offset
          : math.max(0, total - _chunkSizeBytes);
      final end = math.min(start + _chunkSizeBytes, total);
      final outcome = await _sendChunk(
        run,
        record.sessionId,
        source,
        start,
        end,
      );
      switch (outcome) {
        case ChunkAccepted(offset: final committed, :final complete):
          if (complete) return outcome;
          if (committed >= total) {
            run.sessions.remove(record.fileKey);
            throw const _FileFailed(
              PhoneBackupFailureReason.refused,
              'held whole but not committed',
            );
          }
          offset = committed;
          run.sessions.write(record.copyWith(offset: offset));
        case ChunkOffsetMismatch(offset: final committed):
          if (committed <= offset &&
              ++stalledResyncs > UploadConfig.maxChunkAttempts) {
            run.sessions.remove(record.fileKey);
            throw const _FileFailed(
              PhoneBackupFailureReason.refused,
              'the offset would not move',
            );
          }
          offset = committed;
        case ChunkSessionGone():
          run.sessions.remove(record.fileKey);
          // Canceled from the Jobs page: a new session would undo that.
          if (await _guard(() => _client.wasCanceled(record.sessionId))) {
            throw const _FileFailed(
              PhoneBackupFailureReason.canceled,
              'canceled',
            );
          }
          return null;
        case ChunkRejected(:final statusCode):
          // The Quark ended the session with its answer either way.
          run.sessions.remove(record.fileKey);
          if (statusCode == 422) throw const _ChecksumMismatch();
          unawaited(_client.deleteSession(record.sessionId));
          throw _FileFailed(
            PhoneBackupFailureReason.refused,
            'chunk refused ($statusCode)',
          );
      }
    }
  }

  /// Sends one chunk, again on a failed connection, and gives up on the
  /// Quark after [UploadConfig.maxChunkAttempts]. Re-checks Wi-Fi and run
  /// state before every attempt and after a failure so nothing retries over
  /// mobile data once Wi-Fi drops (#4734).
  Future<ChunkUploadOutcome> _sendChunk(
    _Run run,
    String sessionId,
    UploadChunkSource source,
    int start,
    int end,
  ) async {
    for (var attempt = 1; ; attempt++) {
      await _ensureCanSend(run);
      try {
        return await _client.putChunk(
          sessionId: sessionId,
          source: source,
          start: start,
          end: end,
          totalSize: source.size,
        );
      } on UnauthorizedException {
        throw const _Unreachable('signed out', fatal: true);
      } catch (e) {
        await _ensureCanSend(run);
        if (attempt >= UploadConfig.maxChunkAttempts) {
          throw _Unreachable('chunk $start-$end: $e');
        }
        await Future<void>.delayed(_chunkRetryBackoff * attempt);
      }
    }
  }

  /// Runs a request that is not a chunk, sorting what it throws into "the
  /// Quark is not there" and "the Quark said no".
  static Future<T> _guard<T>(Future<T> Function() request) async {
    try {
      return await request();
    } on UnauthorizedException {
      throw const _Unreachable('signed out', fatal: true);
    } on _FileFailed {
      rethrow;
    } catch (e) {
      if (isQuarkUnreachableError(e)) throw _Unreachable('$e');
      throw _FileFailed(PhoneBackupFailureReason.refused, '$e');
    }
  }
}

/// One file's size and SHA-256 as the phone read them.
typedef _HashedFile = ({int size, String sha256});

/// Files the Quark lands under one number (#4212): a client-made [id] and
/// every file name in the group.
typedef _UploadGroup = ({String id, List<String> names});

/// The asset and file a background upload would carry.
typedef _HandOff = (PhoneBackupAsset, PhoneBackupFile);

/// An asset and the hash of each of its files the ledger does not hold,
/// keyed by part.
class _Hashed {
  const _Hashed(this.asset, this.files, {this.downloaded});

  final PhoneBackupAsset asset;
  final Map<String, _HashedFile> files;

  /// The files as downloaded from iCloud, which whoever downloaded them
  /// releases. Null when the asset is on the phone and is opened to upload.
  final PhoneBackupFiles? downloaded;
}

/// What one run works with, and how it is going.
class _Run {
  _Run({
    required this.account,
    required this.settings,
    required this.serial,
    required this.sharedRoot,
    required this.ledger,
    required this.sessions,
    required this.partial,
    required this.handOffMinBytes,
    required this.isLowOnSpace,
  });

  final PhoneBackupAccount account;
  final PhoneBackupSettings settings;

  /// The storage device this run sends to: built-in storage, `''`, for the
  /// shared library.
  final String serial;

  /// The shared library's folder when this run sends there, null when it
  /// sends to the account's home.
  final String? sharedRoot;
  final PhoneBackupLedger ledger;
  final UploadSessionStore sessions;
  final bool partial;

  /// Where each hash settled in this run landed, empty for one the Quark
  /// already knew. A second copy of the same photo is recorded against it
  /// instead of being sent again.
  final Map<String, String> settled = {};

  /// The assets this run found only in iCloud.
  final List<PhoneBackupAsset> inICloud = [];

  /// The assets this run could not back up.
  final Set<String> failed = {};

  /// How many of [inICloud] this run still has to get, 0 until it turns to
  /// them.
  int gettingFromICloud = 0;

  /// How many downloads from iCloud in a row have failed.
  int consecutiveDownloadFailures = 0;

  /// Whether the phone is too full to download more from iCloud.
  bool isLowOnSpace;

  /// The uploads in flight by hash, each done when its file has landed or
  /// failed.
  final Map<String, Future<void>> sending = {};

  /// Whether the run stopped because the phone left Wi-Fi with Wi-Fi only
  /// on.
  bool leftWifi = false;

  /// Whether the Quark failed to answer at some point.
  bool unreachable = false;

  /// How many files in a row could not reach the Quark.
  int consecutiveUnreachable = 0;

  /// Set once the run should take no more work.
  bool stopped = false;

  /// The smallest file this run gives the phone's background uploader.
  final int handOffMinBytes;

  /// The size of each file with the background uploader, by the id it was
  /// handed over under, whichever run did.
  final Map<String, int> inFlight = {};

  /// The ids this run handed over.
  final Set<String> ownHandOffs = {};

  /// Assets whose bytes the background uploader is sending for another copy.
  final List<_Hashed> copies = [];

  /// Since this run last asked a full uploader what it had finished.
  Stopwatch? lastHandOffCheck;

  /// Set once the Quark showed it cannot date files now, so the run asks it
  /// to date nothing more.
  bool datingStopped = false;

  /// Each file this run has asked the Quark to date, by device and path,
  /// mapped to whether it succeeded. A refused path is asked about once a
  /// run; a second asset sharing a dated path awaits the first attempt and
  /// marks itself dated only when it succeeded.
  final Map<String, Future<bool>> dateAttempts = {};
}

/// The Quark could not be reached, so the file is left for the next run.
/// [fatal] ends the run at once.
class _Unreachable implements Exception {
  const _Unreachable(this.reason, {this.fatal = false});

  final String reason;
  final bool fatal;

  @override
  String toString() => reason;
}

/// The Quark refused the file, or the phone could not read it.
class _FileFailed implements Exception {
  const _FileFailed(this.reason, this.detail);

  final PhoneBackupFailureReason reason;
  final String detail;

  @override
  String toString() => detail;
}

/// The phone's background uploader is already sending the same bytes for
/// another copy of the photo.
class _CopyInFlight implements Exception {
  const _CopyInFlight();
}

/// The file went to the phone's background uploader (#4164).
class _HandedOff implements Exception {
  const _HandedOff();
}

/// The Quark's hash of the uploaded bytes did not match the phone's (422).
class _ChecksumMismatch implements Exception {
  const _ChecksumMismatch();
}
