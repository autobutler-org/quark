import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/phone_backup_prefs.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';

/// Offers phone backup to whoever signs in on this phone (#5571): once as a
/// full page right after signing in, and after that as a card at the top of
/// Photos until backup is on or the card is dismissed for good.
///
/// [isOfferDue] is what the router reads to open the page. It turns true only
/// after an explicit sign-in, never for a launch on a stored session, and
/// [markOffered] settles it for this phone and account. [showsCard] is what
/// Photos reads. Both stay false off iOS and Android, in Demo mode, for an
/// account without the Photos app, and until the account's settings and apps
/// have been read, so nothing flashes up and goes away again.
///
/// Neither turns backup on: only [turnOn] does, when the person taps it.
/// Every platform and service call is a constructor parameter, so a test
/// passes fakes.
class PhoneBackupOfferController extends ChangeNotifier {
  /// Creates a controller over the real app unless overridden.
  PhoneBackupOfferController({
    PhoneBackupController? backup,
    PhoneBackupAccount? Function() account =
        PhoneBackupController.signedInAccount,
    Listenable? accountChanges,
    ValueListenable<int>? signIns,
    bool Function()? isDemo,
    bool Function()? hasPhotosApp,
    Future<PhoneBackupOfferRecord> Function(String accountKey) loadOffer =
        PhoneBackupPrefs.loadOffer,
    Future<void> Function(String accountKey, {bool offered, bool dismissed})
        saveOffer =
        PhoneBackupPrefs.saveOffer,
  }) : _backup = backup ?? PhoneBackupController.instance,
       _account = account,
       _accountChanges =
           accountChanges ??
           Listenable.merge([
             AppSettings.instance.sessionTokenNotifier,
             AppSettings.instance.activeHostNotifier,
             AppSettings.instance.apps,
             AppSettings.instance.demoMode,
           ]),
       _signIns = signIns ?? AppSettings.instance.signIns,
       _isDemo = isDemo ?? (() => AppSettings.instance.demoMode.value),
       _hasPhotosApp = hasPhotosApp ?? _appHasPhotos,
       _loadOffer = loadOffer,
       _saveOffer = saveOffer;

  /// The app's one controller, which `main` starts.
  static final PhoneBackupOfferController instance =
      PhoneBackupOfferController();

  /// Whether the Quark has said the account holds the Photos app. Until it
  /// has, [AppSettings.hasApp] would answer yes for every app.
  static bool _appHasPhotos() =>
      AppSettings.instance.apps.value?.contains(AppId.photos) ?? false;

  final PhoneBackupController _backup;
  final PhoneBackupAccount? Function() _account;
  final Listenable _accountChanges;
  final ValueListenable<int> _signIns;
  final bool Function() _isDemo;
  final bool Function() _hasPhotosApp;
  final Future<PhoneBackupOfferRecord> Function(String accountKey) _loadOffer;
  final Future<void> Function(String accountKey, {bool offered, bool dismissed})
  _saveOffer;

  final ValueNotifier<bool> _isOfferDue = ValueNotifier(false);
  bool _started = false;
  bool _disposed = false;

  /// Whether somebody signed in since the app opened and has not been offered
  /// backup yet.
  bool _signedIn = false;

  /// The account [_offer] was read for, null while it is being read.
  String? _loadedKey;
  String? _loadingKey;
  PhoneBackupOfferRecord _offer = const (offered: false, dismissed: false);

  bool _isTurningOn = false;
  Object? _error;

  /// Whether the page offering backup should open now. Changes only when the
  /// answer does, so the router can listen to it.
  ValueListenable<bool> get isOfferDue => _isOfferDue;

  /// Whether Photos shows the card that turns backup on.
  bool get showsCard => _canOffer && !_offer.dismissed;

  /// Whether backup is on.
  bool get isEnabled => _backup.settings.enabled;

  /// Whether a backup is copying photos now.
  bool get isRunning => _backup.isRunning;

  /// How the backup is going, null while it is off.
  String? get statusText => isEnabled
      ? PhoneBackupText.statusLine(_backup.status) ??
            PhoneBackupText.statusLine(
              const PhoneBackupStatus(phase: PhoneBackupPhase.running),
            )
      : null;

  /// Whether [turnOn] is under way.
  bool get isTurningOn => _isTurningOn;

  /// Why the last [turnOn] did not turn backup on, for `Errors.message`. Null
  /// when it did, or when the person closed one of its questions.
  Object? get error => _error;

  bool get _canOffer {
    final key = _account()?.key;
    return key != null &&
        key == _loadedKey &&
        _backup.isSupported &&
        !_isDemo() &&
        _hasPhotosApp() &&
        !isEnabled;
  }

  /// Follows sign-ins, the account, and the backup's own switch. Does nothing
  /// off iOS and Android.
  void start() {
    if (_started || !_backup.isSupported) return;
    _started = true;
    _signIns.addListener(_onSignIn);
    _accountChanges.addListener(_onChanged);
    _backup.addListener(_onChanged);
    _onChanged();
  }

  void _onSignIn() {
    _signedIn = true;
    _onChanged();
  }

  void _onChanged() {
    final key = _account()?.key;
    if (key == null) {
      _loadedKey = null;
      _signedIn = false;
      _error = null;
    } else if (key != _loadedKey && key != _loadingKey) {
      unawaited(_load(key));
    }
    _notify();
  }

  Future<void> _load(String key) async {
    _loadedKey = null;
    _loadingKey = key;
    _error = null;
    try {
      // The backup's own settings first: until they are read it says off for
      // an account that turned it on long ago.
      await _backup.load();
      final offer = await _loadOffer(key);
      if (_disposed || _account()?.key != key) return;
      _offer = offer;
      _loadedKey = key;
    } catch (e) {
      debugPrint('[phone_backup_offer_controller.dart] No offer: $e');
    } finally {
      if (_loadingKey == key) _loadingKey = null;
    }
    _notify();
  }

  void _notify() {
    if (_disposed) return;
    _isOfferDue.value = _signedIn && _canOffer && !_offer.offered;
    notifyListeners();
  }

  /// Remembers that this account was offered backup on this phone, so the
  /// page never opens for it again.
  Future<void> markOffered() async {
    _signedIn = false;
    await _remember(offered: true);
  }

  /// Puts the card in Photos away for good, for this account on this phone.
  Future<void> dismissCard() => _remember(dismissed: true);

  Future<void> _remember({bool offered = false, bool dismissed = false}) async {
    final key = _account()?.key;
    if (key == null) return;
    _offer = (
      offered: offered || _offer.offered,
      dismissed: dismissed || _offer.dismissed,
    );
    _notify();
    await _saveOffer(key, offered: offered, dismissed: dismissed);
  }

  /// Turns backup on, asking what [PhoneBackupController.setEnabled] asks.
  /// [error] says why when it stays off because the phone refused its photos
  /// or something failed.
  Future<void> turnOn({
    required PhoneBackupDevicePicker pick,
    required PhoneBackupMobileDataAsker askMobileData,
  }) async {
    if (_isTurningOn) return;
    _isTurningOn = true;
    _error = null;
    _notify();
    try {
      await _backup.setEnabled(true, pick: pick, askMobileData: askMobileData);
      if (!isEnabled && _backup.photoAccess == PhoneBackupAccess.denied) {
        _error = const MessageException(PhoneBackupText.noAccess);
      }
    } catch (e) {
      debugPrint('[phone_backup_offer_controller.dart] Not turned on: $e');
      _error = e;
    } finally {
      _isTurningOn = false;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_started) {
      _signIns.removeListener(_onSignIn);
      _accountChanges.removeListener(_onChanged);
      _backup.removeListener(_onChanged);
    }
    _isOfferDue.dispose();
    super.dispose();
  }
}
