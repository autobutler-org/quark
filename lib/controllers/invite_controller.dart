import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/connection_controller.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/models/invite_link.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/user_invitation.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/invitations_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

typedef CheckInvitationFn = Future<CheckedInvitation> Function(String code);
typedef AcceptInvitationFn =
    Future<AcceptedInvitation> Function({
      required String code,
      required String username,
      required String password,
    });
typedef AcceptSessionFn = Future<void> Function(LoginResult result);
typedef EnablePhoneBackupFn =
    Future<void> Function({
      required PhoneBackupDevicePicker pick,
      required PhoneBackupMobileDataAsker askMobileData,
    });

/// State behind the invited family member's first-minute onboarding flow
/// (#4450):
///
/// 1. Connect to the household Quark from an invitation link (or pasted link
///    or code) and verify that the invitation is still live.
/// 2. Let the person choose their own password and create their account.
/// 3. Show their 16-word recovery phrase once and wait for confirmation.
/// 4. Sign the phone in, trigger automatic per-device remote access setup
///    (#2876) in the background, and offer one-tap phone photo backup (#4162)
///    with a plain progress message before landing in Photos.
///
/// Every service and platform dependency is injectable via constructor
/// parameters defaulting to the real app services so tests pass fakes.
class InviteController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the route [uri].
  InviteController({
    required Uri uri,
    Future<bool> Function(String address) isReachable = AuthService.isReachable,
    Future<void> Function(InviteLink link, String address) useQuark =
        useInvitedQuark,
    CheckInvitationFn checkInvitation = InvitationsService.check,
    AcceptInvitationFn acceptInvitation = InvitationsService.accept,
    AcceptSessionFn acceptSession = AuthService.acceptSession,
    Future<void> Function() triggerRemoteAccess = _defaultTriggerRemoteAccess,
    bool Function() hasActiveHost = _defaultHasActiveHost,
    bool Function() supportsPhoneBackup = PhoneBackupController.runsOnPhone,
    EnablePhoneBackupFn? enablePhoneBackup,
    Future<void> Function()? markBackupOffered,
    Listenable? phoneBackupListenable,
    bool Function()? readBackupEnabled,
    bool Function()? readBackupRunning,
    bool Function()? readBackupAccessDenied,
    String? Function()? readBackupStatusText,
    Listenable? connectionListenable,
    bool Function()? readRemoteAccessReady,
    bool isWeb = kIsWeb,
  }) : _initialUri = uri,
       _isReachable = isReachable,
       _useQuark = useQuark,
       _checkInvitation = checkInvitation,
       _acceptInvitation = acceptInvitation,
       _acceptSession = acceptSession,
       _triggerRemoteAccess = triggerRemoteAccess,
       _hasActiveHost = hasActiveHost,
       _supportsPhoneBackup = supportsPhoneBackup,
       _enablePhoneBackup =
           enablePhoneBackup ??
           (({required pick, required askMobileData}) => PhoneBackupController
               .instance
               .setEnabled(true, pick: pick, askMobileData: askMobileData)),
       _markBackupOffered =
           markBackupOffered ?? PhoneBackupOfferController.instance.markOffered,
       _phoneBackupListenable =
           phoneBackupListenable ?? PhoneBackupController.instance,
       _readBackupEnabled =
           readBackupEnabled ??
           (() => PhoneBackupController.instance.settings.enabled),
       _readBackupRunning =
           readBackupRunning ??
           (() => PhoneBackupController.instance.isRunning),
       _readBackupAccessDenied =
           readBackupAccessDenied ??
           (() =>
               PhoneBackupController.instance.photoAccess ==
               PhoneBackupAccess.denied),
       _readBackupStatusText = readBackupStatusText ?? _defaultBackupStatusText,
       _connectionListenable =
           connectionListenable ?? ConnectionController.instance,
       _readRemoteAccessReady =
           readRemoteAccessReady ??
           (() =>
               ConnectionController.instance.phoneRemoteAccess ==
               PhoneRemoteAccess.ready),
       _isWeb = isWeb {
    _phoneBackupListenable.addListener(_onExternalStateChanged);
    _connectionListenable.addListener(_onExternalStateChanged);
  }

  final Uri _initialUri;
  final Future<bool> Function(String address) _isReachable;
  final Future<void> Function(InviteLink link, String address) _useQuark;
  final CheckInvitationFn _checkInvitation;
  final AcceptInvitationFn _acceptInvitation;
  final AcceptSessionFn _acceptSession;
  final Future<void> Function() _triggerRemoteAccess;
  final bool Function() _hasActiveHost;
  final bool Function() _supportsPhoneBackup;
  final EnablePhoneBackupFn _enablePhoneBackup;
  final Future<void> Function() _markBackupOffered;
  final Listenable _phoneBackupListenable;
  final bool Function() _readBackupEnabled;
  final bool Function() _readBackupRunning;
  final bool Function() _readBackupAccessDenied;
  final String? Function() _readBackupStatusText;
  final Listenable _connectionListenable;
  final bool Function() _readRemoteAccessReady;
  final bool _isWeb;

  InvitationOnboardingStep _step = InvitationOnboardingStep.enterCode;
  InviteLink? _link;
  String? _username;
  String? _quarkName;
  AcceptedInvitation? _accepted;
  bool _phraseAcknowledged = false;
  bool _isSubmitting = false;
  bool _started = false;
  bool _finished = false;
  bool _backupPromptEnabled = false;
  Object? _error;
  Object? _backupError;

  /// Current onboarding step.
  InvitationOnboardingStep get step => _step;

  /// Invited username, once checked.
  String? get username => _username;

  /// Name of the Quark being joined, when known.
  String? get quarkName => _quarkName ?? _link?.displayName;

  /// 16-word recovery phrase generated on this device, once accepted.
  String get recoveryPhrase => _accepted?.recoveryPhrase ?? '';

  /// Whether the person acknowledged saving their recovery phrase.
  bool get phraseAcknowledged => _phraseAcknowledged;

  /// Whether a network or backup call is currently in flight.
  bool get isSubmitting => _isSubmitting;

  /// Whether the onboarding flow has finished and the page should move on.
  bool get finished => _finished;

  /// Whether this device can back up its phone photo library.
  bool get showPhotoBackupStep => _supportsPhoneBackup();

  /// Whether photo backup has been turned on during this flow.
  bool get backupEnabled => _backupPromptEnabled || _readBackupEnabled();

  /// Whether a backup run is currently copying photos.
  bool get isBackupRunning => _readBackupRunning();

  /// Plain-language backup progress text while or after photo backup runs.
  String? get backupStatusText {
    if (!backupEnabled) return null;
    return _readBackupStatusText() ?? 'Checking the photos on this phone';
  }

  /// Raw failure on the active step, or null.
  Object? get error => _error;

  /// Raw failure when turning on photo backup, or null.
  Object? get backupError => _backupError;

  /// Whether automatic remote access setup has finished for this phone.
  bool get remoteAccessReady => _readRemoteAccessReady();

  /// Whether retrying the last connection/check makes sense on [failed].
  bool get canRetry => _link != null;

  /// Where the invited person lands once onboarding finishes (#4450): Photos
  /// when granted, otherwise the account's landing route.
  String get landingRoute {
    final accepted = _accepted;
    if (accepted == null) return AppRoutes.photos;
    if (accepted.landingApp != null && accepted.landingApp!.isNotEmpty) {
      return landingRouteFor(accepted.apps, landingApp: accepted.landingApp);
    }
    if (accepted.apps.contains(AppId.photos)) return AppRoutes.photos;
    return landingRouteFor(accepted.apps);
  }

  /// Starts the flow from the initial route URI. Runs once.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    final hasQuery = _initialUri.queryParameters.isNotEmpty;
    if (!hasQuery) {
      _step = InvitationOnboardingStep.enterCode;
      notifyListeners();
      return;
    }
    final parsed = InviteLink.parseRouteUri(_initialUri);
    if (parsed == null) {
      _fail(const MessageException(Errors.invitationLinkInvalid));
      return;
    }
    await _connectAndCheck(parsed);
  }

  /// Parses and checks an invitation link or code pasted into the code step.
  Future<void> submitCodeInput(String raw) async {
    if (_isSubmitting) return;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      _error = const MessageException(Errors.invitationCodeRequired);
      notifyListeners();
      return;
    }
    final parsed = InviteLink.parseInput(trimmed);
    if (parsed == null) {
      _error = const MessageException(Errors.invitationLinkInvalid);
      notifyListeners();
      return;
    }
    await _connectAndCheck(parsed);
  }

  /// Retries connecting to the Quark and checking the current invitation link.
  Future<void> retry() async {
    final link = _link;
    if (link == null || _isSubmitting) return;
    await _connectAndCheck(link);
  }

  Future<void> _connectAndCheck(InviteLink link) async {
    _link = link;
    _quarkName = link.name;
    _error = null;
    _isSubmitting = true;
    _step = InvitationOnboardingStep.connecting;
    notifyListeners();

    try {
      if (link.hasHosts && !_isWeb) {
        String? address;
        for (final candidate in link.addresses) {
          if (await _isReachable(candidate)) {
            address = candidate;
            break;
          }
          if (isDisposed) return;
        }
        if (address == null) {
          final message = await unreachableMessage(
            link.addresses,
            otherwise: Errors.invitationUnreachable,
          );
          if (!isDisposed) _fail(MessageException(message));
          return;
        }
        await _useQuark(link, address);
        if (isDisposed) return;
      } else if (!_isWeb && !_hasActiveHost()) {
        _fail(const MessageException(Errors.invitationLinkInvalid));
        return;
      }

      final checked = await _checkInvitation(link.code);
      if (isDisposed) return;
      _username = checked.username;
      _quarkName = checked.quarkName;
      _error = null;
      _step = InvitationOnboardingStep.password;
    } catch (error) {
      if (isDisposed) return;
      _fail(error);
      return;
    } finally {
      if (!isDisposed) {
        _isSubmitting = false;
        notifyListeners();
      }
    }
  }

  /// Submits the invited person's chosen password and creates their account.
  Future<void> submitPassword(String password) async {
    final link = _link;
    final username = _username;
    if (_isSubmitting || link == null || username == null) return;

    _isSubmitting = true;
    _error = null;
    notifyListeners();
    try {
      final accepted = await _acceptInvitation(
        code: link.code,
        username: username,
        password: password,
      );
      if (isDisposed) return;
      _accepted = accepted;
      _phraseAcknowledged = false;
      _step = InvitationOnboardingStep.recoveryPhrase;
    } catch (error) {
      if (isDisposed) return;
      if (error is MessageException &&
          error.message == Errors.invitationExpired) {
        _fail(error);
        return;
      }
      _error = error;
    } finally {
      if (!isDisposed) {
        _isSubmitting = false;
        notifyListeners();
      }
    }
  }

  /// Toggles whether the person confirmed saving their recovery phrase.
  void setPhraseAcknowledged(bool acknowledged) {
    if (_phraseAcknowledged == acknowledged) return;
    _phraseAcknowledged = acknowledged;
    notifyListeners();
  }

  /// Stores the new session once the recovery phrase is acknowledged, kicks
  /// off automatic per-device remote access setup (#2876), and either advances
  /// to one-tap phone photo backup (on phones) or finishes into Photos.
  Future<void> continueFromPhrase() async {
    final accepted = _accepted;
    if (!_phraseAcknowledged || _isSubmitting || accepted == null) return;

    _isSubmitting = true;
    _error = null;
    notifyListeners();
    try {
      await _acceptSession(
        LoginResult(
          sessionToken: accepted.sessionToken,
          username: accepted.username,
        ),
      );
      if (isDisposed) return;
      // Start per-device remote access setup automatically in the background
      // (#2876); a Quark without remote access enabled simply leaves it off.
      unawaited(_runRemoteAccessSetup());
      if (_supportsPhoneBackup()) {
        // This step is the offer, so signing in does not open another (#5571).
        unawaited(_markBackupOffered());
        _step = InvitationOnboardingStep.photoBackup;
      } else {
        _finished = true;
      }
    } catch (error) {
      if (isDisposed) return;
      _error = error;
    } finally {
      if (!isDisposed) {
        _isSubmitting = false;
        notifyListeners();
      }
    }
  }

  Future<void> _runRemoteAccessSetup() async {
    try {
      await _triggerRemoteAccess();
    } catch (error) {
      debugPrint(
        '[invite_controller.dart] Remote access setup did not finish: $error',
      );
    }
  }

  /// Turns on phone photo backup with a single tap (#4162, #4450) and keeps
  /// this step open to show the plain progress message until the user taps
  /// **Go to Photos**. [askMobileData] asks once whether backup may use
  /// mobile data (#5565).
  Future<void> enablePhotoBackup({
    required PhoneBackupDevicePicker pick,
    required PhoneBackupMobileDataAsker askMobileData,
  }) async {
    if (_isSubmitting) return;
    _isSubmitting = true;
    _backupError = null;
    notifyListeners();
    try {
      await _enablePhoneBackup(pick: pick, askMobileData: askMobileData);
      if (isDisposed) return;
      if (_readBackupAccessDenied()) {
        _backupError = const MessageException(PhoneBackupText.noAccess);
      } else if (_readBackupEnabled()) {
        _backupPromptEnabled = true;
      }
    } catch (error) {
      if (isDisposed) return;
      _backupError = error;
    } finally {
      if (!isDisposed) {
        _isSubmitting = false;
        notifyListeners();
      }
    }
  }

  /// Skips phone photo backup for now and lands in Photos.
  void skipPhotoBackup() {
    _finished = true;
    notifyListeners();
  }

  /// Moves on to Photos once photo backup is running.
  void openPhotos() {
    _finished = true;
    notifyListeners();
  }

  void _fail(Object error) {
    if (isDisposed) return;
    _error = error;
    _isSubmitting = false;
    _step = InvitationOnboardingStep.failed;
    notifyListeners();
  }

  void _onExternalStateChanged() {
    if (isDisposed) return;
    if (_step == InvitationOnboardingStep.photoBackup) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _phoneBackupListenable.removeListener(_onExternalStateChanged);
    _connectionListenable.removeListener(_onExternalStateChanged);
    super.dispose();
  }

  static bool _defaultHasActiveHost() =>
      AppSettings.instance.activeHost != null;

  static Future<void> _defaultTriggerRemoteAccess() =>
      ConnectionController.instance.check();

  static String? _defaultBackupStatusText() =>
      PhoneBackupText.statusLine(PhoneBackupController.instance.status);
}

/// Saves the Quark [link] points at under [address], pins its certificate, and
/// selects it as the active Quark — matching `useConnectedQuark` (#2345).
Future<void> useInvitedQuark(InviteLink link, String address) async {
  final settings = AppSettings.instance;
  final fingerprint = link.certificateSha256;
  final saved = settings.hosts.indexWhere(
    (h) => normalizeHostAddress(h.hostAddress) == address,
  );
  if (saved < 0) {
    await settings.addHost(
      HostEntry(name: link.displayName, hostAddress: address),
      certificateSha256: fingerprint,
    );
    return;
  }
  if (fingerprint != null) await settings.pinCertificate(address, fingerprint);
  await settings.setActiveIndex(saved);
}
