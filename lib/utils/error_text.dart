// cspell:ignore rewrap webcal
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:quark/models/account_keys.dart';
import 'package:quark/models/backup_status.dart';
import 'package:quark/models/book_manifest.dart';
import 'package:quark/models/book_offline_record.dart';
import 'package:quark/models/calendar_sync_delta.dart';
import 'package:quark/models/chat_outbox_entry.dart';
import 'package:quark/models/computer_backup.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/services/auth_secret.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/local_trust.dart';
import 'package:quark/services/photo_index_service.dart';
import 'package:quark/services/storage_service.dart' show StorageDevice;
import 'package:quark/utils/books_config.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/music_config.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:tailnet_flutter/tailnet_flutter.dart';

/// Whether [platform] (or [defaultTargetPlatform]) is a phone rather than a
/// computer. Flutter tests report Android unless overridden.
bool isPhonePlatform([TargetPlatform? platform]) {
  final target = platform ?? defaultTargetPlatform;
  return target == TargetPlatform.android || target == TargetPlatform.iOS;
}

/// How remote-access copy names this device: `'this phone'` on iOS and
/// Android, `'this computer'` on desktop (#3779, #4097).
String thisDevice([TargetPlatform? platform]) =>
    isPhonePlatform(platform) ? 'this phone' : 'this computer';

/// Whether [host] (a bare [Uri.host]) is a local home-network address rather
/// than a remote-access or public internet address (#5984).
bool _isHomeVoiceHost(String? host) {
  if (host == null || host.isEmpty) return false;
  if (_isTailnetIpv6(host)) return false;
  return isLocalTrustHost(host) || host.toLowerCase().endsWith('.localhost');
}

/// Tailnet IPv6 ULA prefix `fd7a:115c:a1e0::/48`, which falls inside
/// `fc00::/7` ([isLocalTrustHost]) yet reaches a Quark away from home.
bool _isTailnetIpv6(String host) {
  if (!host.contains(':')) return false;
  try {
    final bytes = Uri.parseIPv6Address(host.split('%').first);
    return bytes[0] == 0xfd &&
        bytes[1] == 0x7a &&
        bytes[2] == 0x11 &&
        bytes[3] == 0x5c &&
        bytes[4] == 0xa1 &&
        bytes[5] == 0xe0;
  } on FormatException {
    return false;
  }
}

/// Thrown when an open-time permission check for a standing channel resource
/// finds the underlying file, folder, or album inaccessible or moved (#5538).
class ChatResourceUnavailableException implements Exception {
  const ChatResourceUnavailableException();
}

/// Thrown when persisting or reading a vault integrity head pin in platform
/// secure storage fails (#6035).
class VaultIntegrityPinStorageException implements Exception {
  /// Creates a vault head-pin storage exception with diagnostic [details].
  const VaultIntegrityPinStorageException([this.details]);

  /// Diagnostic reason for logs; never shown directly to users.
  final String? details;
}

/// Every user-facing error string in the app is produced here (#1622).
///
/// Pages and widgets must never build error copy themselves, and must never
/// put a thrown object into text a user reads. `'Save failed: $e'` renders
/// exception class names, OS errno values and full request URIs into the UI —
/// it tells the user nothing they can act on and leaks internals while doing
/// it. Call [Errors.message] instead and pass what the app was trying to do.
///
/// Centralizing has a second payoff: these strings are the app's entire
/// user-facing error vocabulary in one file, so translating them later is a
/// matter of swapping the bodies here for generated `AppLocalizations`
/// lookups, not of hunting sixty interpolations across twenty pages.
///
/// To extend: add a `static` method here, never a string at the call site.
abstract final class Errors {
  /// A short sentence for [error], safe to show a user.
  ///
  /// [action] names what the app was doing, as a bare verb phrase that reads
  /// after "Couldn't" — `'save the file'`, `'load your photos'`, `'delete the
  /// album'`. Lowercase, no trailing period.
  static String message(Object? error, String action) {
    if (error == null) return couldNot(action);
    if (error is UnauthorizedException) return sessionExpired;
    if (error is ServerIdentityMismatchException) {
      return quarkIdMismatch(
        expectedId: error.expectedId,
        presentedId: error.presentedId,
      );
    }
    if (error is ServerIdentityUnconfirmedException) {
      return quarkIdUnconfirmed(presentedId: error.presentedId);
    }
    if (error is ServerIdentityVerificationException) {
      return quarkIdVerificationFailed;
    }
    if (error is SignInRedirectException) return signInRedirected;
    if (error is UnexpectedLegacyClaimException) {
      return unexpectedLegacyClaim(error);
    }
    if (error is KdfParamsOutOfRange) return keyCostOutOfRange;
    if (error is VaultIntegrityPinStorageException) {
      return vaultIntegrityPinStorageFailed;
    }
    if (error is MessageException) return _sentence(error.message);
    if (error is DriveNotConnected) return driveNotConnected;
    if (error is DriveNotResponding) return driveNotResponding;
    if (error is FollowCalendarRefused) return followRefused(error.reason);
    if (error is CalendarSyncConflictException) return calendarSyncConflict;
    if (error is BookRefusal) return bookRefusal(error.code);
    if (error is BookOfflineLowDiskException) {
      return bookOfflineLowDisk(error.bookTitle);
    }
    if (error is BookOfflineLimitExceededException) {
      return bookOfflineLimitExceeded(error.limitBytes);
    }
    if (error is BookOfflineUnsupportedException) {
      return bookOfflineUnsupported;
    }
    if (error is ChatOutboxFullException) return chatOutboxFull;
    if (error is ChatOutboxAttachmentTooLargeException) {
      return error.isWebLimit
          ? chatOutboxAttachmentTooLargeWeb
          : chatOutboxAttachmentTooLarge;
    }
    if (error is ChatOutboxTooManyAttachmentsException) {
      return chatOutboxTooManyAttachments;
    }
    if (error is ChatOutboxLowDiskException) return chatOutboxLowDisk;
    if (error is ChatOutboxAttachmentMissingException) {
      return chatOutboxAttachmentMissing;
    }
    if (error is ChatPostException) {
      final server = error.serverMessage;
      if (server != null && server.trim().isNotEmpty) {
        return _sentence(server);
      }
      return _forStatus(error.statusCode, action);
    }
    if (error is ApiException) return _forStatus(error.statusCode, action);
    // Everything above is an answer from the Quark, which a refused
    // certificate never gets as far as. The handshake failure itself reaches
    // here as whatever the platform threw, so the refusal is read from where
    // it was recorded rather than from the error.
    final settings = AppSettings.instance;
    if (settings.certificateChangedFor(settings.activeHost)) {
      return certificateChanged;
    }
    if (settings.pendingCertificateFor(settings.activeHost) != null) {
      return certificateUnconfirmed;
    }
    if (isQuarkUnreachableError(error)) return quarkDisconnectedInline;
    return couldNot(action);
  }

  /// Why the connection sheet couldn't read remote access status while the
  /// app reaches its Quark by [mode] (#3606). Connected locally or remotely,
  /// the sheet's own header says the app is connected, so a request that got
  /// no answer is a failed status check, not a lost connection. Only
  /// [ConnectionMode.offline] keeps [quarkDisconnectedInline].
  static String remoteAccessStatus(Object? error, ConnectionMode mode) {
    final text = message(error, 'load remote access status');
    return mode != ConnectionMode.offline && text == quarkDisconnectedInline
        ? couldNot('check remote access')
        : text;
  }

  /// A saved Quark presented a different certificate from the one the app
  /// pinned the first time it connected, so the app refuses to talk to it
  /// (#2721). Names the way out: Forget certificate in the Quark's menu.
  static const String certificateChanged =
      "This Quark's security certificate has changed, so the app won't "
      'connect to it. If you reset or reinstalled your Quark, choose Forget '
      "certificate from its menu under Backend hosts, then try again. If you "
      "didn't, you may be on a network that is impersonating it.";

  /// After Forget certificate, the Quark presented a new certificate that the
  /// app holds back until the user compares its fingerprint and trusts it
  /// (#3182). Names where to do that.
  static const String certificateUnconfirmed =
      'This Quark presented a new security certificate. Choose Review '
      'certificate from its menu under Backend hosts, check the fingerprint '
      'matches the one your Quark shows, then trust it and try again.';

  /// A pinned Quark answered a sign-in challenge with a different Quark ID
  /// than the one saved for it (#4873). Names both IDs in plain words and
  /// points to Forget Quark ID under Backend hosts with no "continue anyway".
  static String quarkIdMismatch({
    required String expectedId,
    required String presentedId,
  }) =>
      "This server's Quark ID ($presentedId) doesn't match the Quark ID "
      'saved for your Quark ($expectedId), so sign-in was blocked. If you '
      'reset or reinstalled your Quark, choose Forget Quark ID from its menu '
      'under Backend hosts, then review and trust the new Quark ID. If you '
      "didn't, don't sign in here — you may be on a network that is "
      'impersonating your Quark.';

  /// Inline notice under a saved Quark row in Backend hosts after it failed
  /// its Quark ID check (#4873).
  static String quarkIdChanged({
    required String expectedId,
    String? presentedId,
  }) => presentedId == null || presentedId.isEmpty
      ? "This server couldn't prove Quark ID $expectedId, so sign-in is "
            'blocked. If you reset or reinstalled your Quark, choose Forget '
            'Quark ID from its menu.'
      : 'This server answered with Quark ID $presentedId instead of '
            '$expectedId, so sign-in is blocked. If you reset or reinstalled '
            'your Quark, choose Forget Quark ID from its menu.';

  /// After Forget Quark ID, the Quark presented a new Quark ID that the app
  /// holds back until the user compares it and trusts it (#4873).
  static String quarkIdUnconfirmed({String? presentedId}) =>
      presentedId == null || presentedId.isEmpty
      ? 'This Quark has a new Quark ID waiting for review. Choose Review '
            'Quark ID from its menu under Backend hosts, check that it '
            'matches the one your Quark shows, then trust it and try again.'
      : 'This Quark presented a new Quark ID ($presentedId). Choose Review '
            'Quark ID from its menu under Backend hosts, check that it '
            'matches the one your Quark shows, then trust it and try again.';

  /// A server failed to prove its Quark ID when one was required (#4873).
  static const String quarkIdVerificationFailed =
      "This server couldn't prove its Quark ID, so sign-in was blocked. "
      'Check that you are on the right network and try again.';

  /// Pairing link verification failed because the Quark at that address
  /// presented a different Quark ID than the link named (#4873).
  static String pairingQuarkIdMismatch({
    required String expectedId,
    required String presentedId,
  }) =>
      'The Quark at this address answered with Quark ID $presentedId, not '
      '$expectedId from the pairing link. Nothing was saved. Check the link '
      'and your network, then try again.';

  /// Pairing failed because the server could not prove its Quark ID (#4873).
  static const String pairingQuarkIdFailed =
      "Couldn't verify this Quark's Quark ID, so nothing was saved. Make sure "
      'your Quark is up to date and on this network, then try again.';

  /// A pasted or opened `/connect` pairing link is missing or has an invalid
  /// Quark ID (#4873).
  static const String pairingLinkInvalid =
      "That isn't a valid Quark pairing link. Copy the link from Settings "
      'under Network, then try again.';

  /// A pairing link points at an address that is already saved with a
  /// different Quark ID (#4873). Accepting a new Quark ID requires explicit
  /// re-pairing.
  static String pairingAlreadyPinned({
    required String expectedId,
    required String presentedId,
  }) =>
      'This address is already saved with Quark ID $expectedId, not '
      '$presentedId. If you reset or reinstalled your Quark, choose Forget '
      'Quark ID from its menu under Backend hosts first.';

  /// A sign-in request received an HTTP redirect, which the app refuses to
  /// follow (#4873).
  static const String signInRedirected =
      'This server tried to send your sign-in to another address, so sign-in '
      'was blocked. Check your network and the saved address for your Quark.';

  /// Confirmation copy when choosing Forget Quark ID for a saved Quark (#4873).
  static const String forgetQuarkIdPrompt =
      'Only do this if you reset or reinstalled your Quark. The app will '
      'show you the new Quark ID so you can compare it with Settings '
      'before trusting it.';

  /// Prompt copy in the Review Quark ID dialog (#4873).
  static const String reviewQuarkIdPrompt =
      'Trust this Quark ID only if it matches the one your Quark shows under '
      "Connect a device. If it doesn't, you may be on a network that is "
      'impersonating your Quark.';

  /// Notice when Review Quark ID discovers the Quark still has its previous
  /// Quark ID (#4873).
  static const String reviewQuarkIdUnchanged =
      'This Quark answered with the same Quark ID it had before, so it is '
      'trusted again.';

  /// Explanatory copy when explicitly changing a saved Quark's address (#4873).
  static const String changeAddressPrompt =
      "Changing a saved Quark's address will replace where the app connects. "
      'Enter the new address or paste a pairing link from your Quark.';

  /// Notice in Edit Quark explaining why a saved Quark's address is locked
  /// behind Change address (#4873).
  static const String changeAddressFromMenuHint =
      "To change this Quark's address, choose Change address from its menu "
      'under Backend hosts.';

  /// Warning when changing a saved Quark's address to an older Quark that
  /// does not provide a Quark ID (#4873).
  static const String changeAddressUnpinnedPrompt =
      'The Quark at this new address did not provide a Quark ID. Only '
      'continue if you moved this Quark to an older version.';

  /// Validation copy when the connect form is submitted empty (#4873).
  static const String enterQuarkAddress =
      'Please enter your Quark address or pairing link.';

  /// The Quark writes its own copy in lowercase fragments — "server busy,
  /// please retry". Reshape it so it reads like the rest of the app's text.
  static String _sentence(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return trimmed;
    final capitalized = trimmed[0].toUpperCase() + trimmed.substring(1);
    return '.!?'.contains(capitalized[capitalized.length - 1])
        ? capitalized
        : '$capitalized.';
  }

  /// A file on a drive that is no longer plugged into the Quark (#3981): the
  /// Quark has no drive by that serial, so nothing on it can be opened.
  static const String driveNotConnected =
      "This drive isn't connected to your Quark. Plug it back in, or go back.";

  /// A drive stopped answering while still mounted, or part of it could not
  /// be read (#5953). Tells the user what to check without claiming the whole
  /// drive is gone when one file on it may be damaged.
  static const String driveNotResponding =
      "This drive stopped responding, or part of it couldn't be read. "
      "Check the drive's cable and plug it in again.";

  /// Why the Quark would not follow a calendar's link (#4885), in the words
  /// of someone who was only ever handed "the link".
  static String followRefused(FollowRefusal reason) => switch (reason) {
    FollowRefusal.notACalendar =>
      "That link isn't a calendar. Check you copied the whole link.",
    FollowRefusal.unreachable =>
      "Your Quark couldn't reach that link. Check it and try again later.",
    FollowRefusal.homeNetwork =>
      "That link points inside your home network, which Quark doesn't "
          'follow.',
    FollowRefusal.notALink => "That doesn't look like a web link.",
    FollowRefusal.tooLarge => 'That calendar is too large to follow.',
    FollowRefusal.alreadyFollowed => 'You already follow that calendar.',
    FollowRefusal.tooMany =>
      'You follow as many calendars as Quark allows. Stop following one '
          'first.',
  };

  /// Shown if a calendar sync write encountered a concurrent edit on the Quark
  /// (#5484).
  static const String calendarSyncConflict =
      'This event was changed elsewhere. Sync again to bring both calendars '
      'into step.';

  /// [name]'s chat keys come from an app older than #5244, which has no
  /// X-Wing key, so no safety number or channel key can reach them until
  /// they update.
  static String chatMemberAppOutdated(String name) =>
      "Ask $name to update the Quark app. Until then you can't verify them "
      'or share encrypted chats with them.';

  /// Shown when pinning a message hits the 25-pin per-channel cap (#5498).
  static const String chatPinLimitReached =
      'This channel already has 25 pinned messages. Unpin one to add another.';

  /// A failed chat pin or unpin request (#5498): maps a 409 on pinning to
  /// [chatPinLimitReached], and routes everything else through [message].
  static String chatPin(Object? error, String action) => switch (error) {
    ApiException(statusCode: 409) => chatPinLimitReached,
    _ => message(error, action),
  };

  /// Shown when attaching a channel resource hits the 25-resource cap (#5538).
  static const String chatResourceLimitReached =
      'This channel already has 25 resources. Remove one to add another.';

  /// Shown when a reader opens a channel resource they lack permission to view
  /// or whose target was moved (#5538).
  static const String chatResourceUnavailable =
      "This item isn't available to your account, or it was moved.";

  /// A failed channel resource attach, remove, or open action (#5538).
  static String chatResource(Object? error, String action) => switch (error) {
    ChatResourceUnavailableException() => chatResourceUnavailable,
    ApiException(statusCode: 409) => chatResourceLimitReached,
    _ => message(error, action),
  };

  /// The document editor's status while a failed save waits to try again
  /// (#5389). Short: a phone shows it under the document's name.
  static const String documentWaitingForQuark = 'Waiting for Quark';

  /// The document editor's status once the Quark has refused a save (#5389).
  static const String documentNotSaved = "Couldn't save";

  /// The document editor's status once a newer copy on the Quark stopped a
  /// save (#5391).
  static const String documentChanged = 'Changed elsewhere';

  /// The document editor's status once a save found its document gone (#5391).
  static const String documentMissing = 'Document is gone';

  /// Why a document save stopped to ask (#5391): the document is [missing], or
  /// holds changes made since it was opened.
  static String documentConflict({required bool missing}) => missing
      ? 'This document was deleted or moved. Save to choose what to do with '
            'your edits.'
      : 'This document changed after you opened it. Save to choose which '
            'version to keep.';

  /// The fallback: what the app was doing, and that it didn't work.
  static String couldNot(String action) => "Couldn't $action.";

  /// A Move/Rename destination listing failed. Files was listed a moment
  /// before, so a dropped or timed-out request says what failed rather than
  /// that the Quark is unreachable (#3995).
  static String destinations(Object error) => isQuarkUnreachableError(error)
      ? couldNot('load destinations')
      : message(error, 'load destinations');

  /// The zero-config connect form's own failure: an address that never
  /// answered is a typo as often as it is a sleeping Quark.
  static const String couldNotConnect =
      'Could not connect. Check the address and try again.';

  /// The app reaches its Quark neither at home nor through remote access,
  /// as the connection sheet behind the app bar's indicator says it (#2857).
  static const String quarkOutOfReach =
      "The app can't reach your Quark right now. Check your internet "
      "connection, or try again when you're home.";

  /// The Quark answers, but it is from before the API this app uses (#5792).
  /// The browser gets the Quark's own web app, which always matches it.
  static const String quarkTooOldForApp =
      'Your Quark needs an update to work with this app. At home, an admin '
      'can open your Quark in a web browser and update it in Settings.';

  /// This phone has never paired and is away from home, where it can't
  /// (#3776). Pairing asks the Quark over the home network.
  static const String finishRemoteAccessAtHome =
      'Open Quark once on your home Wi-Fi to finish setting up remote access.';

  /// The Quark has remote access turned off, so this phone has nothing to
  /// set up (#3776).
  static const String quarkRemoteAccessOff =
      'Remote access is off on your Quark. An admin can turn it on in '
      'Settings.';

  /// The Quark is on a network the household runs itself, and this device is
  /// not on it right now (#5660).
  static String ownNetworkNeeded([TargetPlatform? platform]) =>
      'Your Quark is on your own private network. To reach it away from home, '
      'connect ${thisDevice(platform)} to that network.';

  /// Paste in the app's own text menu could not read the clipboard (#6081):
  /// the browser refused, or the page has no clipboard access. The keyboard
  /// still pastes, because the browser does that part itself.
  static String pasteFromMenu([TargetPlatform? platform]) {
    final key = switch (platform ?? defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.iOS => 'Cmd+V',
      _ => 'Ctrl+V',
    };
    return "Couldn't paste from the menu. Click in the box and press $key "
        'instead.';
  }

  /// The connection service has been silent over repeated checks away from
  /// home (#5660). A phone with no internet looks the same, so it says when
  /// the advice applies.
  static const String connectionServiceUnreachable =
      "Can't reach your Quark away from home. Your Quark is still safe on your "
      'home Wi‑Fi. If your internet works and this keeps happening, an admin '
      'can switch to another connection service in Settings > Network when '
      "you're home.";

  /// Why the Quark did not move to another connection service (#5660). The
  /// Quark's own text is a diagnostic from the network layer.
  static String connectionService(Object? error) => switch (error) {
    ApiException(statusCode: 400) =>
      "Your Quark can't use that connection service. Check the address. It "
          'has to start with https:// and be reachable from the internet.',
    ApiException(statusCode: 409) =>
      "This Quark's connection service was set where Quark was installed, so "
          "it can't be changed here.",
    ApiException(statusCode: 500) =>
      "Your Quark couldn't join that connection service. Check the address. If "
          'whoever runs the service gave you a key, enter it too.',
    _ => message(error, 'switch the connection service'),
  };

  /// A custom domain rejected by the Quark (400, #1558).
  static const String customDomainInvalid =
      'Enter a valid subdomain such as home.mydomain.com.';

  /// A custom domain save failure: [customDomainInvalid] for a bare 400, else
  /// [message].
  static String customDomain(Object? error, String action) => switch (error) {
    ApiException(statusCode: 400) => customDomainInvalid,
    _ => message(error, action),
  };

  /// The Quark could not load the list of offline maps (#4278, #5265):
  /// either its internet connection is down or no maps are available at the
  /// download address right now.
  static const String mapCatalogUnreachable =
      "Your Quark couldn't load the list of offline maps right now. Check "
      'its internet connection, or try again later.';

  /// The offline map list loaded, but contains no regions to download
  /// (#5265).
  static const String mapCatalogEmpty =
      'No offline maps are available to download right now. Try again later.';

  /// The Quark answered a pairing with 503: it is still connecting its own
  /// remote access, and the phone asks again on its own (#3776).
  static const String quarkRemoteAccessNotConnected =
      "Your Quark isn't connected to remote access yet. We'll keep trying.";

  /// The Quark answered a pairing with 409: it has no way to add a device
  /// right now — remote access was turned off, it is on its own network, or
  /// it lost its enrollment (#3776). Each has the same way out.
  static String get quarkRefusedThisPhone => quarkRefusedThisDevice();

  /// Device-aware form of [quarkRefusedThisPhone] for [platform].
  static String quarkRefusedThisDevice([TargetPlatform? platform]) =>
      "Your Quark can't add ${thisDevice(platform)} to remote access right "
      'now. An admin can turn remote access off and on again in Settings '
      'to fix it.';

  /// This device paired, but its own connection did not start. The app drops
  /// the pairing and pairs again on the next check at home (#3776).
  static String get phoneRemoteAccessDidNotStart =>
      deviceRemoteAccessDidNotStart();

  /// Device-aware form of [phoneRemoteAccessDidNotStart] for [platform].
  static String deviceRemoteAccessDidNotStart([TargetPlatform? platform]) =>
      "Remote access couldn't start on ${thisDevice(platform)}. It will set "
      "itself up again the next time it's on your home Wi-Fi.";

  /// The Quark no longer accepts this device's key. Re-pairing is automatic at
  /// home, so this shows only while that has not happened yet (#3776).
  static String get phoneRemoteAccessRejected => deviceRemoteAccessRejected();

  /// Device-aware form of [phoneRemoteAccessRejected] for [platform].
  static String deviceRemoteAccessRejected([TargetPlatform? platform]) =>
      'Your Quark stopped accepting ${thisDevice(platform)}. It will set '
      "itself up again the next time it's on your home Wi-Fi.";

  /// Why the Quark's own remote access failed, from the diagnostics'
  /// problem code (#3613), in plain words with what to do. The Quark's raw
  /// error stays in its log.
  static String quarkRemoteAccessProblem(String? problem) => switch (problem) {
    'couldNotGetKey' =>
      "Your Quark couldn't get permission to connect. It tries again by "
          'itself; if this stays, check its internet connection.',
    'couldNotStart' =>
      "Remote access couldn't start on your Quark. Restarting your Quark "
          'may help.',
    'keyRejected' =>
      'Remote access stopped accepting your Quark. Turn remote access off '
          'and on again to fix it.',
    'serviceUnreachable' =>
      "Your Quark couldn't reach its remote access service. It keeps "
          "trying. Check your home internet and, if you use a service of "
          'your own, its address.',
    'needsReconnect' =>
      'Your Quark stopped trying to connect. Turn remote access off and on '
          'again to try again.',
    _ =>
      'Something went wrong with remote access on your Quark. Its log has '
          'the details.',
  };

  /// The Quark's remote access was not connected, so this device did not ask
  /// it to set up yet. It asks again on the next check at home (#3613).
  static String get phonePairingWaitedForQuark => devicePairingWaitedForQuark();

  /// Device-aware form of [phonePairingWaitedForQuark] for [platform].
  static String devicePairingWaitedForQuark([TargetPlatform? platform]) =>
      "Your Quark's remote access wasn't connected yet, so "
      '${thisDevice(platform)} will try again later.';

  /// Setting this device up for remote access failed for a reason the app
  /// cannot name.
  static String get phonePairingFailed => devicePairingFailed();

  /// Device-aware form of [phonePairingFailed] for [platform].
  static String devicePairingFailed([TargetPlatform? platform]) =>
      "Couldn't set up remote access on ${thisDevice(platform)}. It will try "
      "again the next time it's on your home Wi-Fi.";

  /// The device has nowhere safe to keep a sign-in. On a Linux desktop that
  /// is a Secret Service (GNOME Keyring, KWallet) that is missing or locked
  /// (#3148); the Quark accepted the password, so this is not a credentials
  /// error. The sentence does not name those products: a phone shows this
  /// same string, and the UI names no vendor (#3778).
  static const String keyringUnavailable =
      "Couldn't save your sign-in on this computer. Quark keeps it in the "
      'system keyring, so check that one is installed and unlocked, then '
      'try again.';

  /// Headline above a [message], where a page has room for both.
  static const String somethingWentWrong = 'Something went wrong';

  /// Terse form, for a collapsed row whose expanded body carries the detail.
  static const String loadFailedShort = 'Failed to load';

  /// Playback copy. The format is the file's, not the Quark's, so these say so
  /// rather than routing the user through a connection or server explanation.
  static const String unsupportedAudioFormat =
      'Unable to play this audio file. The format may not be supported by '
      'this browser.';

  /// Play pressed on a display kiosk with no Bluetooth speaker connected
  /// (#5466): the kiosk has no built-in speaker to fall back to.
  static const String noSpeaker =
      'No speaker is connected. Turn your speaker on, or pair one in '
      'Settings, then press play.';

  /// The display kiosk's Bluetooth speaker went away mid-song, so playback
  /// paused (#5466). It stays paused until someone presses play.
  static const String speakerDisconnected =
      'The speaker disconnected, so the music paused. Turn it back on and '
      'press play.';

  /// Why a Display speaker action ([action], as for [message]) failed
  /// (#5466). The Quark answers 409 when Bluetooth cannot be managed or
  /// another speaker is pairing, and 404 when the speaker is gone; BlueZ's
  /// own error names never reach the user.
  static String bluetooth(Object? error, String action) {
    if (error is ApiException) {
      switch (error.statusCode) {
        case 404:
          return "Couldn't find that speaker. Turn it on, hold its Bluetooth "
              'button until its light flashes, and find speakers again.';
        case 409:
          return "Couldn't $action. Bluetooth is busy or off on this Quark. "
              'Wait a minute and try again.';
      }
    }
    return message(error, action);
  }

  /// A subtitle file too large for the player to hold (#4710).
  /// A calendar file in Files over what the calendar import takes (#5451).
  static const String calendarFileTooLarge =
      'That calendar file is too large to add.';

  static const String subtitleTooLarge =
      'This subtitle file is too large to show.';

  /// The browser refused a file nothing else explains. It may be damaged as
  /// well as unsupported, so this does not blame the codec (#3423).
  static const String unplayableMedia =
      "This video won't play here. It may be damaged, or in a format this "
      "browser can't play.";

  /// The browser or the phone would not open its picture-in-picture window
  /// (#5841).
  static const String pictureInPictureRefused =
      "Couldn't open picture-in-picture. Play the video and try again.";

  /// Why the video inside a motion photo will not play, under the photo's
  /// badge (#3502). [reason] is the Quark's code for a video it could not
  /// read; null is a video the Quark read and this device's player refused.
  /// The still is fine either way, so none of these blames the photo.
  static String motionVideoUnavailable(String? reason) => switch (reason) {
    'missing' =>
      'The moving part of this photo is not in the file. An app that '
          'edited or shared the photo may have removed it.',
    'damaged' =>
      'The moving part of this photo is damaged, so only the still '
          'picture can be shown.',
    null =>
      "This device can't play the moving part of this photo. The still "
          'picture is not affected.',
    _ =>
      "The moving part of this photo is in a format your Quark can't "
          'read, so only the still picture can be shown.',
  };

  /// "Download as JPEG" saved the original [name] because this device has
  /// no decoder for it (#4188): desktop, or a browser without HEIC.
  /// With [locationKept], the original still carries the location the
  /// account asked to remove (#4177), and the sentence says so.
  static String jpegConversionUnavailable(
    String name, {
    bool locationKept = false,
  }) =>
      "This device can't convert $name to JPEG, so the original was "
      'downloaded.${locationKept ? ' $_locationNotRemoved' : ''}';

  /// [name] downloaded, but with its location: the account asked for it to
  /// be removed, and the Quark cannot remove it from that type (HEIC, TIFF,
  /// RAW, video) yet (#4177).
  static String locationNotRemoved(String name) =>
      'Downloaded $name. $_locationNotRemoved';

  static const String _locationNotRemoved =
      'Location could not be removed from this file type.';

  /// Why the book reader cannot show a book's pages (#4842), in words for
  /// someone who has never heard of DRM or EPUB layouts. Each says what is
  /// wrong with the book, not the app, so the reader knows Download is the
  /// way on.
  static String bookRefusal(BookRefusalCode code) => switch (code) {
    BookRefusalCode.protected =>
      "This book is locked by the store it came from, so Quark can't "
          'open it.',
    BookRefusalCode.fixedLayout =>
      "This book has a fixed page design that Quark can't show yet.",
    BookRefusalCode.malformed =>
      "This book's file is damaged, so Quark can't open it.",
    BookRefusalCode.tooLarge => 'This book is too large for Quark to open.',
  };

  /// Why looking up [word] in the local book dictionary failed (#4879).
  static String bookLookup(Object? error, {required String word}) {
    if (error != null && isQuarkUnreachableError(error)) {
      return "You're offline. Connect to your Quark to look up \"$word\".";
    }
    return message(error, 'look up that word');
  }

  /// Why a book could not be saved offline because the device is out of space
  /// or below the free-space headroom (#4920).
  static String bookOfflineLowDisk([
    String bookTitle = '',
    TargetPlatform? platform,
  ]) {
    final noun = isPhonePlatform(platform) ? 'this phone' : 'this device';
    final clean = bookTitle.trim();
    return clean.isEmpty
        ? 'Not enough space on $noun. Free up some space and try again.'
        : 'Not enough space on $noun to save $clean. Free up some space and '
              'try again.';
  }

  /// Why a book could not be saved offline because it would exceed the
  /// configured storage cap (#4920).
  static String bookOfflineLimitExceeded(int limitBytes) =>
      'Saved books are at your ${StorageDevice.formatBytes(limitBytes)} limit. '
      'Remove a book to make room.';

  /// Why an audiobook or folder book cannot be saved offline in v1 (#4920).
  static const String bookOfflineUnsupported =
      "This kind of book can't be saved offline yet.";

  /// Shown when Read Aloud starts on a device with no offline/local speech
  /// voices installed (#4912).
  static String readAloudNoOfflineVoice([TargetPlatform? platform]) =>
      'No offline voice is installed on ${thisDevice(platform)}. Install one '
      'in Settings under Text-to-speech.';

  /// Shown when Read Aloud reaches a chapter that is not cached and cannot be
  /// fetched while offline (#4912).
  static const String readAloudOfflineChapter =
      "Can't load the next chapter while offline.";

  /// Shown when the platform speech engine reports an error while reading
  /// aloud (#4912).
  static const String readAloudFailed =
      "Couldn't read aloud right now. Try again.";

  /// Plain-language tip in the Read Aloud voice picker explaining where free
  /// higher-quality built-in system voices live on [platform] (#4912).
  static String? readAloudVoiceTip([TargetPlatform? platform]) {
    final target = platform ?? defaultTargetPlatform;
    return switch (target) {
      TargetPlatform.iOS =>
        "More voices are available free in your iPhone's Settings → "
            'Accessibility → Spoken Content → Voices.',
      TargetPlatform.android =>
        'More offline voices are available free in Settings → Accessibility → '
            'Text-to-speech output.',
      _ => null,
    };
  }

  /// A video in a format ([extension], with the dot) the player here will
  /// not open, such as an old home video's WMV or AVI (#6089). It says where
  /// it can't play and what to do next: download it into a player that can.
  /// [isBrowser] defaults to whether this is the web app, and [platform] to
  /// this device's.
  static String unsupportedVideoFormat(
    String extension, {
    bool? isBrowser,
    TargetPlatform? platform,
  }) {
    final where = (isBrowser ?? kIsWeb)
        ? 'in a web browser'
        : 'on ${thisDevice(platform)}';
    return "This video format ($extension) can't play $where. Download it "
        'to watch it in a video player app.';
  }

  /// A container the browser will not open. [extension] is the file's own,
  /// including the dot, so the sentence names that container. The picture
  /// inside may play fine in another container, so this must not blame the
  /// codec (#3429).
  static String unsupportedVideoContainer(String extension) =>
      "This video's container ($extension) isn't supported for in-browser "
      'playback. Download the file to watch it locally.';

  /// The browser opened the file but never produced a picture, so the player
  /// would otherwise sit black with the controls still running (#3429).
  static const String unsupportedVideoCodec =
      "This video's codec isn't supported for in-browser playback. "
      'Download the file to watch it locally.';

  /// Trim was offered, but the player has no duration to cut.
  static const String trimUnavailable =
      "This video can't be trimmed here. Download it to edit it locally.";

  /// Trim was chosen on a container the Quark never cuts, such as an MPEG-TS
  /// file, so the trim bar would only lead to a refused save (#3424).
  static String cantTrimContainer(String extension) =>
      "Your Quark can't trim $extension videos. Download it to edit it "
      'locally.';

  /// Save frame was offered, but the player has no decoded picture.
  static const String saveFrameUnavailable =
      "There's no picture to save from this video. Download it to watch "
      'it locally.';

  /// The media URL names no file, so a trim has nowhere to be written.
  static const String trimPathUnknown =
      "This video can't be trimmed because its location is unknown.";

  /// Edit video was chosen, but the player has no loaded picture to edit.
  static const String videoEditUnavailable =
      "This video can't be edited right now.";

  /// The media URL names no file, so video edits have nowhere to be saved.
  static const String videoEditPathUnknown =
      "This video can't be edited because its location is unknown.";

  /// The media URL names no file, so a frame has nowhere to be saved.
  static const String saveFramePathUnknown =
      "This frame can't be saved because the video's location is unknown.";

  /// A Mermaid diagram in a Markdown file that Mermaid could not draw
  /// (#4523), shown under its source.
  static const String diagramNotDrawn =
      "Couldn't draw this diagram, so its source is shown instead.";

  /// A Mermaid diagram longer than the viewer draws (#4523), shown under its
  /// source.
  static const String diagramTooLarge =
      'This diagram is too long to draw, so its source is shown instead.';

  /// The photo viewer has the file but cannot draw it: a format nothing here
  /// decodes, like JPEG XL (#4200), or bytes that are not a picture.
  static const String photoUnshowable =
      "This photo can't be shown here. You can still download it.";

  /// A photo whose format the Quark cannot decode to edit (415, #4207):
  /// camera RAW, HEIC, AVIF or JPEG XL.
  static const String photoEditUnsupportedFormat =
      "Your Quark can't edit photos in this format.";

  /// A photo too large for the Quark to decode and edit (413, #4207).
  static const String photoEditTooLarge = 'This photo is too large to edit.';

  /// A photo edit failure: [photoEditUnsupportedFormat] for a 415 and
  /// [photoEditTooLarge] for a 413, else [message].
  static String photoEdit(Object? error, String action) => switch (error) {
    ApiException(statusCode: 415) => photoEditUnsupportedFormat,
    ApiException(statusCode: 413) => photoEditTooLarge,
    _ => message(error, action),
  };

  /// Why a file in a list or grid has no thumbnail when nothing could make
  /// one (#3559). A format this device cannot picture is not a fault in the
  /// file, so it says the file may still play or open elsewhere; a file that
  /// could not be read is the one to worry about. A thumbnail that is gone, or
  /// that the Quark would not send, says which (#3509). [isVideo] picks the
  /// noun.
  static String thumbnailUnavailable(
    ThumbnailIssue issue, {
    required bool isVideo,
  }) => switch (issue) {
    ThumbnailIssue.unsupportedFormat when isVideo =>
      "This video's format can't be previewed on this device. The file is "
          'fine and may play elsewhere.',
    ThumbnailIssue.unsupportedFormat =>
      "This photo's format can't be previewed on this device. The file is "
          'fine and may open elsewhere.',
    ThumbnailIssue.unreadable when isVideo =>
      "Couldn't read this file as a video. It may be damaged or incomplete, "
          'or not a video at all.',
    ThumbnailIssue.unreadable =>
      "Couldn't read this file. It may be damaged or incomplete.",
    ThumbnailIssue.missing when isVideo =>
      "There's no preview for this video. It may have been moved or deleted.",
    ThumbnailIssue.missing =>
      "There's no preview for this photo. It may have been moved or deleted.",
    ThumbnailIssue.loadFailed when isVideo =>
      "Couldn't load this video's preview right now. Try again later.",
    ThumbnailIssue.loadFailed =>
      "Couldn't load this photo's preview right now. Try again later.",
  };

  /// A few words for [thumbnailUnavailable], where a grid tile has room.
  static String thumbnailUnavailableShort(ThumbnailIssue issue) =>
      switch (issue) {
        ThumbnailIssue.unsupportedFormat => 'No preview on this device',
        ThumbnailIssue.unreadable => "Couldn't read this file",
        ThumbnailIssue.missing => 'No preview',
        ThumbnailIssue.loadFailed => "Couldn't load preview",
      };

  /// Why the 3D model viewer showed a model's details instead of the model
  /// (#2988). The file is fine to download either way, so each says so.
  static String modelPreview(QuarkModelParseIssue issue) => switch (issue) {
    QuarkModelParseIssue.tooLarge =>
      "This model is too big to preview here. You can still download it.",
    QuarkModelParseIssue.tooManyTriangles =>
      "This model is too detailed to preview here. You can still download it.",
    QuarkModelParseIssue.tooSlow =>
      'This model took too long to open. You can still download it.',
    QuarkModelParseIssue.malformed =>
      "This file couldn't be read as a 3D model. It may be damaged.",
    QuarkModelParseIssue.noSurfaces => 'This model has no surfaces to show.',
  };

  /// A download meant for the photo library went through the save dialog
  /// instead, because the person declined photo access (#3334).
  static const String photoLibraryAccessDenied =
      "Quark isn't allowed to add to your photos, so this was saved as a file "
      'instead. You can allow it in Settings.';

  /// Save to phone (#4167) was refused permission to add to the photo
  /// library, so nothing was saved.
  static const String photoLibraryAddDenied =
      "Quark isn't allowed to add to your photos, so nothing was saved. You "
      'can allow it in Settings.';

  /// A file Save to phone met that the phone's photo library does not take,
  /// such as a camera RAW format Apple Photos refuses.
  static const String photoLibraryRefusesKind =
      "Your phone's photo library doesn't take this kind of file. Download it "
      'instead.';

  /// Why one file of a Save to phone run was not saved (#4167).
  static String saveToPhone(Object? error) =>
      message(error, 'save it to this phone');

  /// Files dropped onto the Photos page that are not images. The page leaves
  /// them out rather than filling the library with them (#2214).
  static String notPhotos(int count) => count == 1
      ? "1 file isn't a photo, so it wasn't uploaded."
      : "$count files aren't photos, so they weren't uploaded.";

  static String _formatExtensionList(List<String> extensions) {
    final names = [for (final e in extensions) e.toUpperCase()];
    return switch (names.length) {
      0 => '',
      1 => names.first,
      2 => '${names[0]} or ${names[1]}',
      _ => '${names.sublist(0, names.length - 1).join(', ')}, or ${names.last}',
    };
  }

  /// Files chosen or dropped on the Books page in a format the Quark does not
  /// list as a book. The page leaves them out (#4900), and says which
  /// formats it takes, from [BooksConfig.extensions].
  static String notBooks(int count) {
    final formats = _formatExtensionList(BooksConfig.extensions);
    return count == 1
        ? "1 file isn't a book, so it wasn't added. Books are $formats files."
        : "$count files aren't books, so they weren't added. Books are "
              '$formats files.';
  }

  /// Files chosen or dropped on the Music page in a format the music library
  /// does not index. The page leaves them out (#6085), and says which formats
  /// it takes, from [MusicConfig.extensions].
  static String notMusic(int count) {
    final formats = _formatExtensionList(MusicConfig.extensions);
    return count == 1
        ? "1 file isn't a supported audio file, so it wasn't uploaded. Music "
              'files are $formats.'
        : "$count files aren't supported audio files, so they weren't "
              'uploaded. Music files are $formats.';
  }

  /// Files chosen or dropped in the cloud import wizard that are not `.zip`
  /// archives (#904).
  static String notZipArchives(int count) => count == 1
      ? "1 file isn't a .zip archive, so it wasn't added."
      : "$count files aren't .zip archives, so they weren't added.";

  /// Destination folder name in the cloud import wizard that contains path
  /// separators or parent-directory traversal (#904).
  static const String invalidImportFolderName =
      "Folder names can't contain slashes or '..'.";

  /// Cloud import canceled by the user or from the Jobs queue (#904).
  static const String cloudImportCanceled =
      'The import was canceled before it finished.';

  /// [failed] of the [total] books added from the Books page did not reach
  /// the Quark (#4900). [reason] is the upload's own sentence for the first
  /// one, already written for a user, when it has one.
  static String booksNotAdded({
    required int failed,
    required int total,
    String? reason,
  }) {
    final head = failed >= total
        ? "Couldn't add ${total == 1 ? 'the book' : 'the books'}."
        : "Couldn't add $failed of $total books.";
    return reason == null || reason.isEmpty ? head : '$head $reason';
  }

  /// [failed] of the [total] songs uploaded from the Music page did not reach
  /// the Quark (#6085). [reason] is the upload's own sentence for the first
  /// one, already written for a user, when it has one.
  static String musicNotUploaded({
    required int failed,
    required int total,
    String? reason,
  }) {
    final head = failed >= total
        ? "Couldn't upload ${total == 1 ? 'the song' : 'the songs'}."
        : "Couldn't upload $failed of $total songs.";
    return reason == null || reason.isEmpty ? head : '$head $reason';
  }

  /// Why the photo library index could not read a photo (#3556), one plain
  /// reason per class the Quark reports, for the list of failed files.
  static String photoIndexFailure(PhotoIndexFailureReason reason) =>
      switch (reason) {
        PhotoIndexFailureReason.undecodable => "Can't be read as a photo",
        PhotoIndexFailureReason.missingConverter =>
          "A camera RAW photo, and this Quark can't convert RAW files",
        PhotoIndexFailureReason.tooLarge => 'Too large to check',
        PhotoIndexFailureReason.unreadable => "Couldn't be opened",
        PhotoIndexFailureReason.unknown => "Couldn't be checked",
      };

  /// Why phone backup could not back up a photo or video (#4166), one plain
  /// reason per [PhoneBackupFailureReason], for the Phone backup screen.
  static String phoneBackupFailure(PhoneBackupFailureReason reason) =>
      switch (reason) {
        PhoneBackupFailureReason.unreadable => "This phone couldn't open it",
        PhoneBackupFailureReason.empty => 'The file is empty',
        PhoneBackupFailureReason.changed =>
          'It changed while it was being backed up',
        PhoneBackupFailureReason.mismatch =>
          "It didn't reach your Quark intact",
        PhoneBackupFailureReason.refused => "Your Quark didn't accept it",
        PhoneBackupFailureReason.canceled => 'Its upload was canceled',
        PhoneBackupFailureReason.expired => 'Its upload kept being cut off',
        PhoneBackupFailureReason.notDownloaded =>
          "It couldn't be downloaded from iCloud",
      };

  /// Why a folder can't be added to this computer's backup (#5574).
  static String computerFolderRefusal(ComputerFolderRefusal reason) =>
      switch (reason) {
        ComputerFolderRefusal.missing =>
          "That folder can't be found. Choose another one.",
        ComputerFolderRefusal.home =>
          'That is your whole home folder, which is mostly settings. Choose '
              'the folders inside it that you care about, such as Documents.',
        ComputerFolderRefusal.system =>
          'That folder belongs to the computer itself. Choose a folder with '
              'your own files, such as Documents.',
        ComputerFolderRefusal.hidden =>
          'That is a hidden folder, which holds settings and passwords. '
              'Choose a folder with your own files, such as Documents.',
        ComputerFolderRefusal.overlaps =>
          'That folder is already being backed up, or shares files with one '
              'that is.',
        ComputerFolderRefusal.quarkData =>
          'That folder is where Quark keeps its own files. Choose another '
              'one.',
        ComputerFolderRefusal.networkDrive =>
          'That folder is on a network drive, which may be your Quark '
              'itself. Choose a folder that is on this computer.',
        ComputerFolderRefusal.notTheSame =>
          'That is a different folder. Choose the same one again, or use Add '
              'folder to back this one up too.',
      };

  /// Why a file on this computer was not copied to the Quark (#5574).
  static String computerBackupSkip(ComputerBackupSkip reason) =>
      switch (reason) {
        ComputerBackupSkip.rebuildable => 'Apps can make these files again',
        ComputerBackupSkip.link => 'A shortcut to another place',
        ComputerBackupSkip.empty => 'The file is empty',
        ComputerBackupSkip.networkDrive => 'A network drive',
        ComputerBackupSkip.cloudOnly =>
          'It is only in the cloud, not on this computer',
        ComputerBackupSkip.tooLarge => 'Too large to back up',
        ComputerBackupSkip.unreadable =>
          "Quark couldn't open it. It will try again next time.",
        ComputerBackupSkip.changed =>
          'It changed while it was being copied. Quark will try again next '
              'time.',
        ComputerBackupSkip.refused =>
          "Your Quark didn't accept it. Quark will try again next time.",
        ComputerBackupSkip.tooOften =>
          'Changes too often to back up. Your Quark has '
              '${ComputerBackupConfig.maxSeparateCopies} copies of it. Delete '
              'one there, or choose Retry to send it again.',
        ComputerBackupSkip.waiting =>
          'It changed a short while ago. Quark will copy it soon.',
        ComputerBackupSkip.canceled =>
          'Its upload was canceled. Quark will try again next time.',
      };

  /// A new name for this computer that already belongs to a backup on the
  /// Quark (#5574).
  static const String computerNameTaken =
      'Your Quark already has a backup with that name. Choose another name.';

  /// Guest upload link refusal copy (#4183): plain language for owners
  /// managing write-only album upload links, falling back to [message].
  static String guestUpload(Object? error, String action) => switch (error) {
    ApiException(statusCode: 403) =>
      'Only the owner of a regular photo album can manage guest upload links.',
    ApiException(statusCode: 410) =>
      'This upload link has expired. Extend it or create a new one.',
    ApiException(statusCode: 413) =>
      'This upload link has reached its photo or storage limit.',
    ApiException(statusCode: 415) =>
      'Only photos and videos can be added through a guest upload link.',
    ApiException(statusCode: 429) =>
      'Too many requests right now. Wait a moment and try again.',
    _ => message(error, action),
  };

  /// Why checking or updating photo backup status failed (#3701): plain copy
  /// for bounded hash requests (413) and bad requests (400), else [message].
  static String backupStatus(Object? error, String action) => switch (error) {
    ApiException(statusCode: 413) =>
      'Too many photos were checked at once. Try again.',
    ApiException(statusCode: 400) =>
      "Couldn't check your photo backup status right now. Try again.",
    _ => message(error, action),
  };

  /// Plain-English reason why one photo or video is in the backup status
  /// "not yet" list (#3701).
  static String backupStatusNotYetReason(BackupNotYetReason reason) =>
      switch (reason) {
        BackupNotYetReason.waitingForWifi => 'Waiting for Wi-Fi',
        BackupNotYetReason.fileChangedSinceUpload =>
          'File changed since upload',
        BackupNotYetReason.deletedOnQuark => 'Deleted on your Quark',
        BackupNotYetReason.waitingOnICloud => 'Only in iCloud',
        BackupNotYetReason.waitingForDrive => 'Waiting for storage drive',
        BackupNotYetReason.waitingToBackUp => 'Waiting to back up',
        BackupNotYetReason.uploading => 'Backing up now',
        BackupNotYetReason.unreadable => phoneBackupFailure(
          PhoneBackupFailureReason.unreadable,
        ),
        BackupNotYetReason.emptyFile => phoneBackupFailure(
          PhoneBackupFailureReason.empty,
        ),
        BackupNotYetReason.checksumMismatch => phoneBackupFailure(
          PhoneBackupFailureReason.mismatch,
        ),
        BackupNotYetReason.refused => phoneBackupFailure(
          PhoneBackupFailureReason.refused,
        ),
        BackupNotYetReason.canceled => phoneBackupFailure(
          PhoneBackupFailureReason.canceled,
        ),
        BackupNotYetReason.expired => phoneBackupFailure(
          PhoneBackupFailureReason.expired,
        ),
        BackupNotYetReason.notDownloaded => phoneBackupFailure(
          PhoneBackupFailureReason.notDownloaded,
        ),
      };

  /// An action on a selection of photos that failed for [failed] of the
  /// [total] it ran on (#4154). Names how many, and adds why when the reason
  /// says more than that it failed. [action] words the action for the photos
  /// it is handed, a bare verb phrase as in [message]:
  /// `(photos) => 'download $photos'`.
  static String selection(
    Object? error,
    String Function(String photos) action, {
    required int failed,
    required int total,
  }) {
    final photos = failed < total
        ? '$failed of $total photos'
        : total == 1
        ? 'the photo'
        : 'the $total photos';
    final act = action(photos);
    final reason = message(error, act);
    return reason.contains(act) ? reason : '${couldNot(act)} $reason';
  }

  /// Taking photos out of the private collection while it is locked: the
  /// Quark refuses with a 403 (#3499). Unlocking lasts a few minutes, so
  /// this also follows an unlock that ran out.
  static const String privateLocked =
      'Your private photos are locked. Enter your password to open them, '
      'then try again.';

  /// A password that didn't open the private collection: the Quark answered
  /// 403 (#4487).
  static const String privateWrongPassword =
      "That password isn't right. Your private photos stay locked.";

  /// Archiving one photo, making it private, or undoing either, that
  /// failed. [privateLocked] for a 403, else as [message].
  static String photoMark(Object? error, String action) => switch (error) {
    ApiException(statusCode: 403) => privateLocked,
    _ => message(error, action),
  };

  /// The same as [photoMark] for a selection, worded as [selection].
  static String photoMarkSelection(
    Object? error,
    String Function(String photos) action, {
    required int failed,
    required int total,
  }) => switch (error) {
    ApiException(statusCode: 403) => privateLocked,
    _ => selection(error, action, failed: failed, total: total),
  };

  /// Moving photos into or out of the shared library when there isn't one
  /// for this account anymore (#4181).
  static const String sharedLibraryOff =
      "The shared library is turned off, or you're no longer in it.";

  /// Why the Quark left photos out of a move into or out of the shared
  /// library (#4181), as the error a selection's message words. [reason] is
  /// the Quark's code; one that says only that the move failed adds nothing.
  static Exception sharedLibrarySkip(String reason) => switch (reason) {
    'read_only' => const MessageException(
      'You can only move photos you have permission to change.',
    ),
    'not_found' => const MessageException(
      'Your Quark no longer has them where they were. Refresh and try again.',
    ),
    _ => Exception('shared library move skipped a photo: $reason'),
  };

  /// Opening the private collection with a password that failed:
  /// [privateWrongPassword] for a 403, else as [message].
  static String privateUnlock(Object? error) => switch (error) {
    ApiException(statusCode: 403) => privateWrongPassword,
    _ => message(error, 'open your private photos'),
  };

  /// Why a selection holding a photo only the phone has can't be favorited,
  /// downloaded, shared, copied or deleted (#4154). The tooltip on those
  /// actions, so it names the way out.
  static const String selectionHasPhonePhotos =
      'Only works on photos stored on your Quark. Deselect the photos from '
      'this phone to use it.';

  /// A collage or animated GIF the Quark could not make because it could not
  /// open enough of the photos (#4190): a damaged file, or one it
  /// has no decoder for.
  static const String montageNothingToOpen =
      "The Quark couldn't open enough of these photos to make this.";

  /// What a saved collage or animated GIF left out: the photos the Quark could
  /// not open, by [names] (#4190).
  static String montageLeftOut(List<String> names) =>
      "Left out ${names.join(', ')}: the Quark couldn't open "
      "${names.length == 1 ? 'it' : 'them'}.";

  /// An album name a sibling already has, ignoring case — what the Quark's
  /// 409 means for creating, renaming or moving an album.
  static const String albumNameTaken =
      "There's already an album with that name here.";

  /// An album name with a `/` in it, which the Quark refuses with a 400.
  static const String albumNameHasSlash = "Album names can't contain a slash.";

  /// A new collection saved without a name.
  static const String collectionNeedsName = 'Give the collection a name.';

  /// A collection saved with no rule, which the Quark refuses (#3570).
  static const String collectionNeedsRule =
      'Add at least one rule, so the collection knows which photos to show.';

  /// Rules the Quark could not read, such as a range that ends before it
  /// starts or a broken file-name pattern (400, #3570).
  static const String collectionRulesInvalid =
      "Those rules can't be used. Check the dates and the file names.";

  /// An auto-add rule saved with no date, folder or tag (#3568, #4568).
  static const String autoAddNeedsRule =
      'Choose a date, a folder or a tag, so the album knows which photos to '
      'add.';

  /// An auto-add rule the Quark could not read, such as a range that ends
  /// before it starts or a tag it refuses (400, #3568, #4568).
  static const String autoAddRuleInvalid =
      "That rule can't be used. Check the dates and tags.";

  /// An auto-add rule that didn't save. [autoAddRuleInvalid] for a 400.
  static String autoAdd(Object? error, String action) => switch (error) {
    ApiException(statusCode: 400) => autoAddRuleInvalid,
    _ => album(error, action),
  };

  /// A collection that didn't save. [collectionRulesInvalid] for a 400, and
  /// [albumNameTaken] for a 409.
  static String collection(Object? error, String action) => switch (error) {
    ApiException(statusCode: 400) => collectionRulesInvalid,
    _ => album(error, action),
  };

  /// A calendar event whose end is not after its start (#1144).
  static const String calendarEndBeforeStart =
      'The event has to end after it starts.';

  /// A repeating calendar event whose last date is before its first (#2524).
  static const String calendarRepeatEndsBeforeStart =
      "The repeat can't end before the event starts.";

  /// A birthday or anniversary whose optional year is not four digits in the
  /// supported range (#4820).
  static const String calendarInvalidYear =
      'Enter a four-digit year, or leave it blank.';

  /// A birthday or anniversary on February 29 with a non-leap year (#4820).
  static const String calendarNotLeapYear =
      'February 29 is only in leap years.';

  /// A file or folder name that is nothing but spaces, or nothing at all.
  static const String nameBlank = "The name can't be blank.";

  /// A new file's name with a `/` in it, which would name a folder too.
  static const String nameHasSlash = 'The name cannot contain "/"';

  /// A spreadsheet tab name another tab in the same sheet has, ignoring case.
  static const String sheetNameTaken =
      "There's already a sheet with that name here.";

  /// A file or folder name longer than a filesystem allows one name to be.
  static const String nameTooLong = 'That name is too long. Try a shorter one.';

  /// A failed album create, rename or move. A 409 gets [albumNameTaken] — the
  /// generic "it changed while you were working" would send the user to retry
  /// a name that will clash again. [action] is as in [message].
  static String album(Object? error, String action) =>
      error is ApiException && error.statusCode == 409
      ? albumNameTaken
      : message(error, action);

  /// A playlist name another of the account's playlists already uses, ignoring
  /// case: the Quark's 409 for creating or renaming a playlist (#4371).
  static const String playlistNameTaken =
      'You already have a playlist with that name.';

  /// A playlist name the Quark refused as empty or unsafe (400, #4371).
  static const String playlistNameInvalid = "That playlist name can't be used.";

  /// A failed playlist create, rename or update. A 409 gets
  /// [playlistNameTaken] and a 400 gets [playlistNameInvalid].
  static String playlist(Object? error, String action) => switch (error) {
    ApiException(statusCode: 409) => playlistNameTaken,
    ApiException(statusCode: 400) => playlistNameInvalid,
    ApiException(statusCode: 413) => playlistTooLarge,
    _ => message(error, action),
  };

  /// The household has looking up lyrics online turned off: the Quark's 403
  /// for a lookup.
  static const String lyricsLookupOff =
      'Looking up lyrics online is turned off for this Quark.';

  /// Too many lyrics searches in a short time: the Quark's 429.
  static const String lyricsLookupBusy =
      'Too many lyrics searches just now. Wait a minute, then try again.';

  /// The lyrics service did not answer, or sent something the Quark could
  /// not read: its 502 and 504.
  static const String lyricsLookupNoAnswer =
      "The lyrics service didn't answer. Try again in a little while.";

  /// The song already has a lyrics file: the Quark's 409 for saving
  /// looked-up lyrics.
  static const String lyricsAlreadySaved =
      'This song already has lyrics saved with it.';

  /// A failed online lyrics search or save. [action] is as in [message].
  static String lyricsLookup(Object? error, String action) => switch (error) {
    ApiException(statusCode: 403) => lyricsLookupOff,
    ApiException(statusCode: 409) => lyricsAlreadySaved,
    ApiException(statusCode: 429) => lyricsLookupBusy,
    ApiException(statusCode: 502 || 504) => lyricsLookupNoAnswer,
    _ => message(error, action),
  };

  /// Lyrics past what the Quark keeps for one song: its 413 for saving
  /// lyrics a person typed or pasted.
  static const String lyricsTooLong =
      'These lyrics are too long to save. Shorten them, then try again.';

  /// A failed save of lyrics a person typed or pasted. [action] is as in
  /// [message].
  static String lyricsSave(Object? error, String action) => switch (error) {
    ApiException(statusCode: 413) => lyricsTooLong,
    _ => message(error, action),
  };

  /// A playlist file larger than Quark's 4 MiB playlist limit (#3001).
  static const String playlistTooLarge =
      'That playlist file is too large. Playlist files can be at most 4 MB.';

  /// A playlist import file that could not be parsed or had no songs (#3001).
  static const String playlistImportInvalid =
      "Couldn't read that playlist file. Pick an M3U, M3U8, PLS, or XSPF "
      'file.';

  /// Importing a playlist file failed (#3001).
  static String playlistImport(Object? error) => switch (error) {
    ApiException(statusCode: 409) => playlistNameTaken,
    ApiException(statusCode: 413) => playlistTooLarge,
    ApiException(statusCode: 400) => playlistImportInvalid,
    _ => message(error, 'import the playlist'),
  };

  /// Exporting a playlist file failed (#3001).
  static String playlistExport(Object? error) => switch (error) {
    ApiException(statusCode: 413) => playlistTooLarge,
    _ => message(error, 'export the playlist'),
  };

  /// Smart playlist rules that the Quark refused as invalid (400, #3001).
  static const String smartPlaylistInvalidRules =
      'Check the playlist name and rules, then try again.';

  /// A smart playlist file larger than Quark's 64 KB rule cap (413, #3001).
  static const String smartPlaylistTooLarge =
      'That smart playlist has too many rules to save.';

  /// Creating, updating, renaming, snapshotting, or deleting a smart playlist
  /// failed (#3001).
  static String smartPlaylist(Object? error, String action) => switch (error) {
    ApiException(statusCode: 409) => playlistNameTaken,
    ApiException(statusCode: 400) => smartPlaylistInvalidRules,
    ApiException(statusCode: 413) => smartPlaylistTooLarge,
    _ => message(error, action),
  };

  /// A classical work was not found or is no longer readable (#2995).
  static const String classicalWorkNotFound =
      'That work is no longer in your music library.';

  /// Loading a classical work or composer view failed (#2995).
  static String classicalWork(Object? error) => switch (error) {
    ApiException(statusCode: 404) => classicalWorkNotFound,
    _ => message(error, 'load the work'),
  };

  /// Loading a composer page failed (#2995).
  static String classicalComposer(Object? error) =>
      message(error, 'load the composer');

  /// Saving the play queue as a playlist when nothing is playing or queued
  /// (#3000).
  static const String musicQueueEmptyToSave =
      'There are no songs in the queue to save yet.';

  /// Saving the play queue as a playlist failed (#3000).
  static String musicQueueSavePlaylist(Object? error) =>
      playlist(error, 'save the queue as a playlist');

  /// A photo edit preset name another of the account's presets has, ignoring
  /// case: the Quark's 409 for saving or renaming a preset (#4205).
  static const String presetNameTaken =
      'You already have a preset with that name.';

  /// A new preset past the most an account keeps: the Quark's 422.
  static const String tooManyPresets =
      'You have as many presets as you can keep. Delete one first.';

  /// A failed preset save or rename. A 409 or 422 gets its own sentence, as
  /// trying again would fail the same way. [action] is as in [message].
  static String preset(Object? error, String action) => switch (error) {
    ApiException(statusCode: 409) => presetNameTaken,
    ApiException(statusCode: 422) => tooManyPresets,
    _ => message(error, action),
  };

  /// A RAW photo that exceeds the Quark's decode budget (#4208).
  static const String rawTooLarge =
      'This RAW photo is too large for your Quark to develop.';

  /// A RAW development call on a file that is not a camera RAW (#4208).
  static const String notRawPhoto = 'This photo is not a camera RAW file.';

  /// Another heavy RAW decode is already running on the Quark (#4208).
  static const String rawDevelopBusy =
      'Your Quark is busy developing another photo. Try again in a moment.';

  /// A failed camera RAW development request (#4208): `'develop the RAW
  /// photo'`, `'save the RAW recipe'`, `'save a developed copy'`, or
  /// `'auto-develop the photo'`.
  static String rawDevelop(Object? error, String action) => switch (error) {
    ApiException(statusCode: 413) => rawTooLarge,
    ApiException(statusCode: 422) => notRawPhoto,
    ApiException(statusCode: 503) => rawDevelopBusy,
    _ => message(error, action),
  };

  /// A photo tag name another of the account's tags has, ignoring case: the
  /// Quark's 409 for creating or renaming a tag (#3567).
  static const String photoTagNameTaken =
      'You already have a tag with that name.';

  /// A failed photo tag change or load: `'tag the photos'`, `'rename the
  /// tag'`, `'remove the tag'` or `'load your tags'`. A 409 gets
  /// [photoTagNameTaken], as trying the same name again would fail the same
  /// way. [action] is as in [message].
  static String photoTag(Object? error, String action) => switch (error) {
    ApiException(statusCode: 409) => photoTagNameTaken,
    _ => message(error, action),
  };

  /// A failed file tag change or load: `'tag the files'`, `'rename the tag'`,
  /// `'remove the tag'` or `'load your tags'` (#337). Shares the same name
  /// conflict copy as [photoTag].
  static String fileTag(Object? error, String action) =>
      photoTag(error, action);

  /// An export the Quark refused because the account can't add files to the
  /// chosen folder (403, #3501).
  static const String exportFolderNotWritable =
      "You can't add files to that folder. Choose another one.";

  /// An export the Quark refused because the chosen folder, or one of the
  /// chosen albums, is no longer there (404, #3501).
  static const String exportSomethingGone =
      'That folder or one of those albums is no longer there. Choose again.';

  /// A photo export that didn't start. [exportFolderNotWritable] for a 403
  /// and [exportSomethingGone] for a 404 name the choice to change.
  static String exportStart(Object? error) => switch (error) {
    ApiException(statusCode: 403) => exportFolderNotWritable,
    ApiException(statusCode: 404) => exportSomethingGone,
    _ => message(error, 'start the export'),
  };

  /// A download of a copy in [format] that failed. A format only a recent
  /// Quark writes ([newFormat]) that comes back not found most likely met a
  /// Quark too old to write it (#6095), and **Change** offers the others.
  static String saveCopy(
    Object? error, {
    required String format,
    bool newFormat = false,
  }) => switch (error) {
    ApiException(statusCode: 404) when newFormat =>
      "Couldn't save as $format. This Quark may need an update, or tap "
          'Change to pick another format.',
    _ => message(error, 'download the file'),
  };

  /// A photo export that ended with [failed] photos not copied and [copied]
  /// files copied (#3501). Never reads as success: a partial export says
  /// plainly that some photos are missing from it.
  static String exportPartial({required int failed, required int copied}) {
    final photos = failed == 1 ? '1 photo was' : '$failed photos were';
    final done = copied == 1 ? '1 file was' : '$copied files were';
    return "The export didn't finish: $photos not copied. $done copied.";
  }

  /// A photo export that stopped without naming a photo it couldn't copy:
  /// the job failed outright or was canceled (#3501).
  static const String exportStopped =
      "The export stopped before it finished, so some photos weren't copied. "
      'You can try again from Jobs.';

  /// Why one photo was left out of an export: [missing] when its original
  /// wasn't in its folder, otherwise it was there but couldn't be copied.
  static String exportFailureReason({required bool missing}) => missing
      ? 'The original is missing from its folder.'
      : "The original couldn't be copied.";

  /// An export whose result couldn't be read back (#3501).
  static String exportSummary(Object? error) =>
      message(error, 'check how the export went');

  /// An upload the Quark refused with a 409: something in that folder
  /// already has the name. The user answers it by keeping both or replacing.
  static const String fileNameTaken =
      "There's already a file with that name here.";

  /// A failed upload or new file. A 409 gets [fileNameTaken] — the generic
  /// "it changed while you were working" would send the user to retry a name
  /// that will clash again. [action] is as in [message].
  static String upload(Object? error, String action) =>
      error is ApiException && error.statusCode == 409
      ? fileNameTaken
      : message(error, action);

  /// A restore the Quark refused with a 409: the item's original path is
  /// taken, and a restore never overwrites.
  static const String restoreConflict =
      'Something is already at that location. Move or rename it, then '
      'restore again.';

  /// A failed restore from the trash. A 409 gets [restoreConflict] — the
  /// generic "it changed while you were working" would send the user to retry
  /// something that will fail the same way. [action] is as in [message].
  static String restore(Object? error, String action) =>
      error is ApiException && error.statusCode == 409
      ? restoreConflict
      : message(error, action);

  /// A restore or verify of a backup drive's newest backup, when the drive
  /// holds no complete backup yet (#4032).
  static const String noBackupsYet =
      'There are no backups on this drive yet. Back up onto it first.';

  /// A plugged-in drive the Quark sees but cannot mount until it restarts: it
  /// was plugged into a container after the container started, so it has no
  /// device node (#4018).
  static const String driveNeedsRestart =
      "Quark can't reach this drive until it restarts.";

  /// A backup deleted while a backup onto its drive, or a restore from it,
  /// is running: the Quark answers 409 (#4044).
  static const String backupDriveBusy =
      'A backup or restore is using this drive. Try again once it finishes.';

  /// A failed request about a backup drive's backups. A 404 the service
  /// raised for the newest backup gets [noBackupsYet], a 409 gets
  /// [backupDriveBusy]. [action] is as in [message].
  static String backupRun(Object? error, String action) => switch (error) {
    ApiException(statusCode: 404) => noBackupsYet,
    ApiException(statusCode: 409) => backupDriveBusy,
    _ => message(error, action),
  };

  /// The restore wizard was opened with no backup drive plugged in (#5393).
  static const String driveRestoreNoDrive =
      'No backup drive is plugged into this Quark. Plug it in, wait a '
      'moment, then look again.';

  /// What the sign-in page says after a restore from a backup drive (#5393).
  static const String driveRestoreSignIn =
      'Your Quark is back. Sign in with the name and password you used '
      'before. Your files are still being copied.';

  /// Showing the Backup Key failed (#5393): a 403 is the wrong login
  /// password, anything else is [message].
  static String backupKey(Object? error) => switch (error) {
    ApiException(statusCode: 403) => 'That password is not right. Try again.',
    _ => message(error, 'show the Backup Key'),
  };

  /// Why a Quark with no account would not restore from a backup drive, or
  /// would not check one (#5393). A [DriveRestoreRefusedException] carries the
  /// Quark's reason as a code, and the sentence for it is written here. A
  /// code this app does not know falls back to the Quark's own sentence, which
  /// it writes for a person to read. Anything else is [message].
  static String driveRestore(Object? error, String action) {
    if (error is! DriveRestoreRefusedException) return message(error, action);
    final earlier = error.earlierRuns.isEmpty
        ? ''
        : ' An earlier backup on this drive may still work.';
    return switch (error.code) {
      'invalid_backup_key' =>
        'That is not a Backup Key. A Backup Key is 16 words, written down '
            'when backups were set up.',
      'wrong_backup_key' =>
        'Those words do not open this drive. Check each word against your '
            'written copy and try again. Nothing on the drive was changed.',
      'drive_not_found' =>
        'The backup drive is not plugged in any more. Plug it back in and '
            'try again.',
      'already_set_up' =>
        'This Quark is already set up, so a backup cannot replace what is '
            'on it. Sign in instead.',
      'backup_from_newer_version' =>
        error.requiredQuarkVersion == null
            ? 'This backup was made by a newer Quark. Update this Quark, '
                  'then try again. Nothing on the drive was changed.'
            : 'This backup was made by Quark ${error.requiredQuarkVersion}, '
                  'which is newer than this one. Update this Quark, then try '
                  'again. Nothing on the drive was changed.',
      'not_enough_space' =>
        error.neededBytes == null || error.freeBytes == null
            ? 'This Quark does not have room for the files in the backup.'
            : 'This Quark does not have room for the files in the backup: '
                  'they need ${StorageDevice.formatBytes(error.neededBytes!)} and '
                  '${StorageDevice.formatBytes(error.freeBytes!)} is free.',
      'backup_unreadable' =>
        'The newest backup on this drive is damaged and cannot be read.'
            '$earlier Nothing on the drive was changed.',
      _ => error.serverMessage ?? couldNot(action),
    };
  }

  /// A snapshot backup job that ended FAILED, from its `errorMsg`. A backup
  /// that did not fit says so in words the Quark wrote for the user ("not
  /// enough space on Backup A for this backup: delete old backups or use a
  /// bigger drive"), which reads as a sentence (#4044). Any other `errorMsg`
  /// is a diagnostic and never reaches this copy.
  static String backupFailed(String? errorMsg) =>
      errorMsg != null && errorMsg.startsWith('not enough space on ')
      ? _sentence(errorMsg)
      : "The backup didn't finish. Try again.";

  /// A conversion or retry refused with a 403. The output lands beside the
  /// video, so the account has to be able to save files in its folder.
  static const String cantSaveInFolder = "You can't save files in that folder.";

  /// A file that is there but that the Quark can't read as a video: damaged,
  /// or in a container it doesn't parse. The Quark answers it with a 422
  /// (#3417).
  static const String unreadableVideo =
      "Your Quark can't read this video. It may be damaged, or in a format "
      "it doesn't support.";

  /// A conversion the Quark accepted but couldn't queue: the job was never
  /// created, so there is nothing to follow under Jobs (#3422).
  static const String transcodeNotQueued =
      "Your Quark couldn't queue the conversion, so no job was started. Try "
      'again in a moment.';

  /// A file that is there but in a container the Quark doesn't read, or not
  /// a video at all: an AVI, or a document renamed `.mp4` (#3423).
  static const String videoUnsupportedFormat =
      "Your Quark can't open this file as a video. It's in a format your "
      "Quark doesn't support, or it isn't a video.";

  /// A video whose file is damaged or cut short (#3423).
  static const String videoDamaged =
      "This video is damaged or incomplete, so your Quark can't open it.";

  /// A trim of an MP4 or MOV saved in fragments, the way some cameras and
  /// streaming apps write them (#3423).
  static const String cantTrimFragmented =
      "This video was saved in a streaming layout your Quark can't trim. "
      'Download it to edit it on your computer.';

  /// A trim of a video in a format the Quark never cuts, such as MPEG-TS.
  static const String cantTrimFormat =
      "Your Quark can't trim videos in this format. Download it to edit it "
      'on your computer.';

  /// The sentence for the cause a [VideoRefusal] names, or null when it
  /// names none this app knows.
  static String? _videoRefusal(Object? error) => switch (error) {
    VideoRefusal(reason: 'unsupported_format') => videoUnsupportedFormat,
    VideoRefusal(reason: 'damaged') => videoDamaged,
    VideoRefusal(reason: 'fragmented') => cantTrimFragmented,
    VideoRefusal(reason: 'cannot_trim') => cantTrimFormat,
    _ => null,
  };

  /// A photo export the Quark refused (#4209): a 415 is a photo it cannot
  /// read, which gets [cantReadPhotoToExport], and a 403 a folder the
  /// person cannot add to. [count] is how many photos were being exported.
  static String photoExport(Object? error, {required int count}) =>
      switch (error) {
        ApiException(statusCode: 415) => cantReadPhotoToExport,
        ApiException(statusCode: 403) => cantSaveInFolder,
        _ => message(
          error,
          count == 1 ? 'export the photo' : 'export the photos',
        ),
      };

  /// The Quark has no decoder for the photo, or it is over the size a
  /// decode admits (#4209).
  static const String cantReadPhotoToExport =
      "The Quark can't read this photo to export it. RAW and very large "
      "photos can't be exported yet.";

  /// A conversion that could not be started. A 422 names its cause, or gets
  /// [unreadableVideo] when it names none; a 403 gets [cantSaveInFolder] and
  /// a 500 [transcodeNotQueued].
  static String transcode(Object? error) =>
      _videoRefusal(error) ??
      switch (error) {
        ApiException(statusCode: 403) => cantSaveInFolder,
        ApiException(statusCode: 422) => unreadableVideo,
        ApiException(statusCode: 500) => transcodeNotQueued,
        _ => message(error, 'convert the video'),
      };

  /// A trim the Quark refused with a 422 that named no cause: the video's
  /// container can't be cut on the device, or the file can't be read as a
  /// video.
  static const String cantTrimVideo =
      "Your Quark can't trim this video. It may be damaged, or in a format "
      "it can't cut.";

  /// A trim that failed. A 422 names its cause, or gets [cantTrimVideo] when
  /// it names none.
  static String trim(Object? error) =>
      _videoRefusal(error) ??
      switch (error) {
        ApiException(statusCode: 422) => cantTrimVideo,
        _ => message(error, 'trim the video'),
      };

  /// Saving edits to a video failed (#4210).
  static String videoEdit(Object? error) =>
      _videoRefusal(error) ??
      switch (error) {
        ApiException(statusCode: 403) => cantSaveInFolder,
        ApiException(statusCode: 422) => unreadableVideo,
        _ => message(error, 'save edits to the video'),
      };

  /// Reverting a video to its original failed (#4210).
  static String revertVideoEdit(Object? error) => switch (error) {
    ApiException(statusCode: 403) => cantSaveInFolder,
    ApiException(statusCode: 409) => 'This video is already at its original.',
    _ => message(error, 'revert the video to its original'),
  };

  /// A trim of a recording (#4930) the Quark refused with a 422: whatever
  /// cause it named, the file is not one the device can cut.
  static const String cantTrimRecording =
      "Your Quark can't trim this recording. It may be damaged, or in a "
      "format it can't cut.";

  /// A trim of a recording that failed. A 422 gets [cantTrimRecording]; the
  /// video sentences [trim] gives would call a voice memo a video.
  static String trimRecording(Object? error) => switch (error) {
    ApiException(statusCode: 422) => cantTrimRecording,
    _ => message(error, 'trim the recording'),
  };

  /// Trim was offered in the audio player, but the player has no duration
  /// to cut yet.
  static const String recordingTrimUnavailable =
      "This recording can't be trimmed until it has loaded.";

  /// The audio player's media URL names no file, so a rename or a trim has
  /// nothing to change.
  static const String recordingPathUnknown =
      "This recording can't be changed because its location is unknown.";

  /// Recording a voice memo (#4930) was refused the microphone: the user
  /// said no to the prompt now or before. A browser asks again from the
  /// address bar; a phone only from its Settings, which never prompt again
  /// on their own. Either way, Try again picks it up from there.
  static String microphoneDenied({required bool web}) => web
      ? "Quark can't hear you yet. To record, allow the microphone for this "
            'page: click the microphone or lock symbol next to the web '
            'address, choose Allow, then try again.'
      : "Quark can't hear you yet. To record, open Settings on this "
            'device, turn on the microphone for Quark, then come back and '
            'try again.';

  /// A voice memo stopped with nothing in it, so there is nothing to save.
  static const String voiceMemoEmpty =
      'Nothing was recorded, so there is nothing to save. Try again.';

  /// [microphoneDenied] for a voice message in chat (#5837), which records on
  /// a computer too, where there is nothing to press but the microphone.
  static String voiceMessageMicrophoneDenied({required bool web}) => web
      ? "Quark can't hear you yet. To record, allow the microphone for this "
            'page: click the microphone or lock symbol next to the web '
            'address, choose Allow, then press the microphone again.'
      : "Quark can't hear you yet. To record, open Settings on this "
            'device, turn on the microphone for Quark, then press the '
            'microphone again.';

  /// Joining a voice room (#5939) failed. The Quark's own refusals, such as a
  /// full room, already read as sentences.
  static String voiceRoomJoin(
    Object? error, {
    bool isBrowser = kIsWeb,
    String? host,
  }) => switch (error) {
    ApiException(statusCode: 404) =>
      "You can't join this channel's voice room.",
    TunnelException(code: TunnelErrorCode.voicePortTaken) =>
      'Another app on ${thisDevice()} is using the connection voice rooms '
          'need away from home. Close it, then join again.',
    ChatRoomUnreachable() => voiceRoomUnreachable(
      isBrowser: isBrowser,
      atHome: _isHomeVoiceHost(
        host != null && host.isNotEmpty ? host : absoluteApiUri('').host,
      ),
    ),
    _ => message(error, 'join the voice room'),
  };

  /// The Quark answered, but no sound could travel between it and this device
  /// (#5941, #5984). Away from home a browser has no tunnel of its own, so it
  /// points to the Quark app; on a local address it gives the same network
  /// advice as the apps.
  static String voiceRoomUnreachable({
    required bool isBrowser,
    required bool atHome,
  }) => isBrowser && !atHome
      ? "Can't reach voice on this Quark. If you're away from home, join "
            'from the Quark app. Otherwise, try again in a moment or ask an '
            "admin to check that the network lets the Quark's voice port "
            'through.'
      : "Can't reach voice on this Quark. Try again in a moment. If it keeps "
            'happening, ask an admin to check that the network lets the '
            "Quark's voice port through.";

  /// This account has no key of the channel yet, so it could neither talk nor
  /// hear in its voice room.
  static const String voiceRoomWaitingForKey =
      "You can join once someone in this channel shares its key with you. "
      'That happens by itself when one of them opens Quark.';

  /// A web page may use a microphone only over HTTPS (#5940), so this stands
  /// where the join button would be.
  static const String voiceRoomNeedsApp =
      'To join voice here, use the Quark app. A browser needs a secure '
      '(https) address to use your microphone.';

  /// This browser can't encrypt sound before sending it (#5940), and a voice
  /// room is never joined without that.
  static const String voiceRoomBrowserCantEncrypt =
      "This browser can't encrypt voice, so you can't join from here. Update "
      'it, or use the Quark app.';

  /// A voice room was refused the microphone, so this device only listens.
  static String voiceRoomMicrophoneDenied({required bool web}) => web
      ? "You're listening, but no one can hear you. To talk, allow the "
            'microphone for this page: click the microphone or lock symbol '
            'next to the web address, choose Allow, then unmute.'
      : "You're listening, but no one can hear you. To talk, open Settings on "
            'this device, turn on the microphone for Quark, then unmute.';

  /// Recording a voice message or a voice memo while in a voice room (#5943).
  static const String voiceRoomHasMicrophone =
      "You can't record while you're in a voice room, because it's using the "
      'microphone. Leave the room, then try again.';

  /// The microphone wouldn't start, or its encryption never got ready.
  static const String voiceRoomMicrophoneFailed =
      "You're listening, but the microphone didn't start. Unmute to try "
      'again.';

  /// The microphone chosen in a voice room (#5986) wouldn't open.
  static const String voiceRoomMicrophoneSwitchFailed =
      "Couldn't use that microphone. Check that it's connected and that no "
      'other app is using it.';

  /// The microphone in use in a voice room was unplugged (#5986).
  static const String voiceRoomMicrophoneGone =
      "Your microphone was disconnected, so you're now using the system "
      'default.';

  /// The camera didn't start in a voice room (#5845) because of [error].
  static String voiceRoomCamera(Object error, {required bool web}) =>
      switch (error) {
        ChatRoomCameraFailed(problem: ChatRoomCameraProblem.denied) =>
          web
              ? 'Quark may not use your camera. Click the camera or lock '
                    'symbol next to the web address, choose Allow, then turn '
                    'the camera on again.'
              : 'Quark may not use your camera. Open Settings on this device, '
                    'turn on the camera for Quark, then turn it on again here.',
        ChatRoomCameraFailed(problem: ChatRoomCameraProblem.missing) =>
          "Couldn't find a camera. Connect one, then try again.",
        ChatRoomCameraFailed(problem: ChatRoomCameraProblem.busy) =>
          "The camera didn't start. Close any other app that is using it, "
              'then try again.',
        _ => message(error, 'turn the camera on'),
      };

  /// The camera chosen in a voice room (#5845) wouldn't open.
  static const String voiceRoomCameraSwitchFailed =
      "Couldn't use that camera. Check that it's connected and that no other "
      'app is using it.';

  /// The camera in use in a voice room went off by itself (#5845).
  static const String voiceRoomCameraStopped =
      'Your camera was disconnected, so it is now off.';

  /// A voice room dropped and could not be joined again in time because of
  /// [error].
  static String voiceRoomLost(
    Object? error, {
    bool isBrowser = kIsWeb,
    String? host,
  }) =>
      'The voice room was disconnected. '
      '${error == null ? quarkDisconnectedInline : voiceRoomJoin(error, isBrowser: isBrowser, host: host)}';

  /// This account joined a voice room on another device, which takes it out of
  /// the one here.
  static const String voiceRoomJoinedElsewhere =
      'You joined a voice room on another device, so you left this one.';

  /// The Quark took this account out of a voice room, as it does when they can
  /// no longer read the channel.
  static const String voiceRoomRemoved = "You're no longer in the voice room.";

  /// Someone took this account out of a voice room (#6011).
  static const String voiceRoomTakenOut =
      'You were taken out of the voice room.';

  /// Someone in a voice room whose sound isn't played, because the app can't
  /// tell it is theirs.
  static const String voiceRoomUnheard =
      "You can't hear them: Quark couldn't confirm their encryption key.";

  /// Voice messages that wouldn't download or open and were passed over while
  /// playing one after another (#5838). Short: a phone's player bar has little
  /// room.
  static String voiceMessagesSkipped(int count) =>
      count == 1 ? 'Skipped a message' : 'Skipped $count messages';

  /// A voice message stopped with nothing in it.
  static const String voiceMessageEmpty =
      'Nothing was recorded, so there is nothing to send. Try again.';

  /// None of the voice messages picked could go into one file (#5839).
  static const String voiceMessagesNoneJoined =
      'None of these voice messages can be joined into one file. Save them '
      'from their own menus.';

  /// What saving [total] voice messages as one file came to, when only
  /// [saved] of them could be joined (#5839).
  static String voiceMessagesLeftOut({required int saved, required int total}) {
    final left = total - saved;
    return 'Saved $saved of $total. '
        '${left == 1 ? '1 was recorded in another format. Save it from its own menu.' : '$left were recorded in another format. Save those from their own menus.'}';
  }

  /// A PowerPoint file the Quark could not read: damaged, not really a
  /// PowerPoint file, or past the import's size limits (#1171).
  static const String unreadablePowerPoint =
      "Quark couldn't read that PowerPoint file. It may be damaged or too "
      'large to import.';

  /// A file picked to import that is not a PowerPoint file, refused before
  /// it is uploaded.
  static const String notPowerPoint =
      'Choose a PowerPoint file: .pptx, .pptm or .ppsx.';

  /// A PowerPoint import the Quark refused. A 400 is the file's fault, so it
  /// gets [unreadablePowerPoint]; a 403 means the folder beside it is not
  /// writable, so it gets [cantSaveInFolder].
  static String importPowerPoint(Object? error) => switch (error) {
    ApiException(statusCode: 400) => unreadablePowerPoint,
    ApiException(statusCode: 403) => cantSaveInFolder,
    _ => message(error, 'import the presentation'),
  };

  /// A slide chart's data past what a chart holds (#1160): the limits of
  /// `ChartData` in quark_slides.
  static const String chartTooLarge =
      'A chart holds at most 50 series, 500 categories and 5,000 values.';

  /// A cell of a slide chart's data that has to be a number and is not.
  static const String chartValueNotNumber = 'Enter a number.';

  /// "Paste" in a chart's data with no table on the clipboard.
  static const String chartPasteNoTable =
      "The clipboard doesn't hold a table. Copy cells from a spreadsheet "
      'first.';

  /// A slide chart's data that could not be applied. Data past the chart
  /// limits is refused with an [ArgumentError], which gets [chartTooLarge].
  static String chartData(Object? error) => switch (error) {
    ArgumentError() => chartTooLarge,
    _ => message(error, 'update the chart'),
  };

  /// A retry the Quark refused. Only a failed job can be retried, so a 409
  /// means this one didn't fail; a 422 that names a cause, such as a damaged
  /// video, gets the sentence a conversion would (#4255), and one that names
  /// none means the file it used is gone or no longer reads; a 404
  /// means the Quark no longer knows the job, or no longer shows it to this
  /// account; a 403 means the account that queued it can't save files in the
  /// folder any more. Retrying again would fail the same way.
  static String retryJob(Object? error) =>
      _videoRefusal(error) ??
      switch (error) {
        ApiException(statusCode: 409) => "That job can't be retried.",
        ApiException(statusCode: 422) =>
          'The file this job used is missing or can no longer be read.',
        ApiException(statusCode: 404) => 'That job no longer exists.',
        ApiException(statusCode: 403) => cantSaveInFolder,
        _ => message(error, 'retry the job'),
      };

  /// A cancel the Quark refused: a 409 means the job had already finished, a
  /// 404 that the Quark no longer knows it or no longer shows it to this
  /// account. A 403 reads as the generic permission copy from [message].
  /// Canceling an upload from the Jobs page. A 404 means it had already
  /// ended.
  static String cancelUpload(Object? error) => switch (error) {
    ApiException(statusCode: 404) => 'That upload has already finished.',
    _ => message(error, 'cancel the upload'),
  };

  static String cancelJob(Object? error) => switch (error) {
    ApiException(statusCode: 409) => 'That job has already finished.',
    ApiException(statusCode: 404) => 'That job no longer exists.',
    _ => message(error, 'cancel the job'),
  };

  /// A job that failed on the Quark. [action] is what it was doing, as in
  /// [message]: `'convert vacation.mkv to MOV'`. A kind the app has no words
  /// for passes null and the job's own [name] is used instead. The job's
  /// error text is a diagnostic and never reaches this copy.
  static String jobFailed({required String? action, required String name}) =>
      action != null
      ? couldNot(action)
      : name.isEmpty
      ? couldNot('finish a job')
      : "$name didn't finish.";

  /// Remote access is switched on but the Quark could not connect. The
  /// Quark's own reason is a diagnostic from the network layer, so it goes to
  /// the log and the user reads this instead, with
  /// [remoteAccessFailingSteps] (#2857).
  static const String remoteAccessFailing =
      "Remote access is still switched on, but your Quark couldn't connect. "
      "It keeps trying, but you can't reach it away from home yet.";

  /// What to try while [remoteAccessFailing], in order, in words for someone
  /// who has never configured a network.
  static const List<String> remoteAccessFailingSteps = [
    'Make sure your home internet is working. Try opening any website on '
        'your home Wi‑Fi.',
    'Try again. If the problem was temporary, this fixes it.',
  ];

  /// The Quark had to join the connection service afresh, which left the
  /// phones behind (#5903).
  static const String phonesNeedPairing =
      'Remote access was set up again, so your phones need a moment at home. '
      'Open Quark on each one while it is on your home Wi‑Fi, and it will '
      'work away from home again.';

  /// Demo mode's samples are bundled with the app, so there is no Quark to
  /// change them on.
  static const String demoModeReadOnly =
      "The demo's samples can't be changed. Exit the demo to use your own "
      'Quark.';

  /// Why SSH access can't be managed on this Quark.
  /// [reason] is the code `GET /api/v1/ssh/status` sends (#2131, #2969).
  static String sshUnavailable(String? reason) => switch (reason) {
    'unsupported_os' =>
      'SSH access can only be managed on a Quark running Linux.',
    'not_service' =>
      "Quark isn't running as a systemd service, so SSH access can't be "
          'managed here.',
    'no_login_shell' =>
      "The quark account doesn't have a login shell configured.",
    'multi_instance' =>
      'SSH access is unavailable in multi-instance mode. Manage host access '
          'through your infrastructure.',
    _ => "SSH access can't be managed on this Quark.",
  };

  /// Why remote access can't be managed on this Quark (#2969).
  /// [reason] is the code `GET /api/v1/settings/remote-access` sends.
  static String remoteAccessUnavailable(String? reason) => switch (reason) {
    'multi_instance' =>
      'Remote access is unavailable in multi-instance mode. Route external '
          'traffic through your load balancer.',
    _ => "Remote access isn't available on this Quark.",
  };

  /// Why the device name can't be changed on this Quark (#2969).
  /// [reason] is the code `GET /api/v1/hostname` sends.
  static String hostnameUnavailable(String? reason) => switch (reason) {
    'multi_instance' =>
      'Device name changes are unavailable in multi-instance mode. Manage '
          'hostnames through your infrastructure.',
    _ => "This Quark can't be renamed.",
  };

  /// Why restarting from Settings is unavailable (#2969).
  /// [reason] is the code `GET /api/v1/admin/restart` sends.
  static String restartUnavailable(String? reason) => switch (reason) {
    'multi_instance' =>
      'Restarting an individual instance is unavailable in multi-instance '
          'mode. Restart containers through your orchestrator.',
    _ => "This Quark can't restart itself.",
  };

  /// Shown on Settings' Storage section when the Quark manages no drives:
  /// in multi-instance mode (#2969) and on a shared host (#5458). [reason] is
  /// the code `GET /api/v1/storage/devices/status` sends.
  static String storageHardwareUnavailable(String? reason) => switch (reason) {
    'multi_instance' =>
      'Hardware drive management is unavailable in multi-instance mode. Only '
          'the configured shared files root is exposed.',
    'shared_host' =>
      'Quark runs beside other services on this computer, so it does not '
          "manage the computer's drives. Your files are kept in Quark's own "
          'folder.',
    _ => "Drives can't be managed on this Quark.",
  };

  /// Shown on Settings' Maintenance section when the server runs in
  /// multi-instance mode (#2969).
  static const String updatesManagedByImage =
      'In-app updates are unavailable in multi-instance mode. Update Quark by '
      'deploying a newer container image.';

  /// Shown on Settings' Updates screen when automatic updates cannot be
  /// managed on this device (#3113).
  static String updatesUnavailable(String? reason) => switch (reason) {
    'unsupported_os' =>
      'Automatic updates are only available on a Quark home device. '
          'Updates for this Quark are handled outside the app.',
    'not_service' || 'ota_not_configured' =>
      'Automatic updates are not set up on this Quark. '
          'Updates are handled by the way Quark is installed here.',
    _ => "Automatic updates aren't available on this device.",
  };

  /// Session gone. The router sends the user to login on the next navigation;
  /// this is what they read in the meantime.
  static const String sessionExpired = 'Your session expired. Sign in again.';

  /// Opening an admin-only page — Users, the vault, Features — as someone
  /// who is not an admin. The router sends them to their landing page and says
  /// this, so following an admin's link does not just land them there
  /// unexplained (#2477, #4114).
  static const String adminOnly = 'Only an admin can open that page.';

  /// Opening an app the signed-in account has not been granted (#4114). The
  /// router sends them to their landing page and says this, matching
  /// [adminOnly] (#2477).
  static const String appNotGranted =
      "Your account doesn't have access to that app.";

  /// Removing, turning off or deleting the only active admin, which the Quark
  /// refuses with a 409.
  static const String lastAdmin =
      'This Quark needs at least one admin. Make someone else an admin first.';

  /// Signing in to an account someone requested that no admin has approved
  /// yet. The Quark refuses it with a 403 whose `status` is `pending`.
  static const String accountPending =
      "Your account request hasn't been approved yet. Ask an admin of this "
      'Quark.';

  /// Signing in to an account an admin turned off: a 403 whose `status` is
  /// `disabled`.
  static const String accountDisabled =
      'This account is turned off. Ask an admin of this Quark.';

  /// Deleting an account, resetting the Quark or starting the vault over with
  /// a password that isn't the account's: a 403 whose error is `incorrect
  /// password` (#2346, #3615).
  static const String incorrectPassword =
      "That password isn't right. Nothing was deleted.";

  /// Signing in a screen from the phone (#3435) with a code the Quark no
  /// longer holds: it lasts five minutes and works once. The screen puts up a
  /// new one by itself.
  static const String displayCodeExpired =
      'That code has run out. The screen shows a new one by itself, so scan '
      'the screen again.';

  /// The sign-in page opened without a screen's code, as when its address
  /// was typed rather than scanned.
  static const String displayCodeMissing =
      'Scan the square on the screen with your phone’s camera to sign it in.';

  /// Connecting a phone by QR code (#2345) with a code the Quark no longer
  /// honors: it lasts two minutes, works once, and ends when the browser that
  /// showed it signs out. The Quark is saved by then, so the phone signs in.
  static const String connectCodeExpired =
      'That code has run out. Sign in with your password, or show a new code '
      'on your computer and scan it again.';

  /// The connect page opened with something other than a Quark's QR code,
  /// or one made by a newer Quark than this app understands.
  static const String connectLinkInvalid =
      'This isn’t a Quark connect code. On your computer, open Settings, '
      'then Connect a phone, and scan the code it shows.';

  /// No host in a connect QR code answered (#2345): the phone is on another
  /// network, or the Quark is off.
  static const String connectUnreachable =
      'Your phone couldn’t reach your Quark. Check that the phone is on the '
      'same Wi-Fi as the Quark, then scan the code again.';

  /// A connect QR code opened in a browser rather than the app: a browser
  /// cannot save a Quark or check its certificate.
  static const String connectNeedsApp =
      'Open this code with the Quark app on your phone.';

  /// A family-member invitation that has expired, was canceled, or has already
  /// been used (#4450). Names what to do next in plain words.
  static const String invitationExpired =
      'This invitation has expired or has already been used. Ask the person '
      'who invited you to send a new invitation.';

  /// Text pasted or opened as an invitation that is neither a Quark invitation
  /// link nor a valid invitation code (#4450).
  static const String invitationLinkInvalid =
      "That doesn't look like a Quark invitation link or code. Ask the person "
      'who invited you to share the invitation again.';

  /// No host in an invitation QR code or link answered (#4450): the phone is
  /// on another network or the Quark is off.
  static const String invitationUnreachable =
      "Your phone couldn't reach your Quark. Make sure you're on the home "
      'Wi-Fi, then try again.';

  /// Submitted an empty invitation link or code field (#4450).
  static const String invitationCodeRequired =
      'Paste your invitation link or code to continue.';

  /// Changing the password with a current password that isn't the account's
  /// (#3022): it doesn't open what the account stores, or the Quark answered
  /// 403 with `incorrect password`.
  static const String wrongCurrentPassword =
      "Your current password isn't right. Your password wasn't changed.";

  /// The two entries of a new password differ.
  static const String passwordsDontMatch = "The new passwords don't match.";

  /// A new password shorter than [minPasswordLength] characters.
  static const String passwordTooShort =
      'Use at least $minPasswordLength characters.';

  /// The shortest password the change-password dialog accepts, the length
  /// account recovery asks for.
  static const int minPasswordLength = 8;

  /// A new password that is the current one again.
  static const String passwordUnchanged =
      'Choose a password different from your current one.';

  /// A Quark with no `GET /auth/salt`, or one that does not report
  /// `legacyRecovery`: it predates auth keys and recovery keys, and this app
  /// never sends the raw password or phrase it would want (#2430).
  static const String quarkTooOld =
      'This Quark needs an update before this app can sign in to it. '
      'Update the Quark, then try again.';

  /// Re-confirming the password of an account the Quark marks `legacy`, from
  /// a session an older app made: the Quark checks only an auth key there,
  /// and the account gets one at its next sign-in through the form (#2430).
  static const String accountTooOld =
      'Sign out and sign in again, then try this again.';

  /// Refusing an unconfirmed `legacy` or `legacyRecovery` claim for an account
  /// this device already pinned as keyed (#2784).
  static String unexpectedLegacyClaim(UnexpectedLegacyClaimException error) =>
      error.kind == LegacyClaimKind.password
      ? 'This Quark unexpectedly asked for your password directly. '
            'Confirm if this Quark was reset before signing in.'
      : 'This Quark unexpectedly asked for your recovery phrase directly. '
            'Confirm if this Quark was reset before resetting your password.';

  /// Unlocking chat with a password that doesn't open the account's chat
  /// keys (#2416). Nothing is sent to the Quark to check it; the keys simply
  /// don't decrypt.
  static const String chatKeysWrongPassword =
      "That password doesn't unlock your messages.";

  /// Recovering an account whose chat keys the recovery phrase doesn't open.
  static const String chatKeysWrongPhrase =
      "That recovery phrase doesn't unlock your messages.";

  /// Setting up a vault or adding a phrase backup with a phrase that does not
  /// match the account's recovery key (#3530).
  static const String wrongRecoveryPhrase =
      "That isn't your account's recovery phrase. Nothing was changed.";

  /// The Quark sent the account's encrypted keys, chat's or the vault's,
  /// with an Argon2id cost below the app's standard or above its ceiling
  /// (#3648). The app refuses to open them: a weaker cost is one only a
  /// changed Quark would send.
  static const String keyCostOutOfRange =
      "Your Quark sent your encryption keys with security settings the app "
      "doesn't accept, so it won't open them. Someone may have changed your "
      "Quark's data.";

  /// Unlocking the vault, or setting it up, with a password that doesn't open
  /// the account's vault key (#3461). Nothing is sent to the Quark to check
  /// it; the key simply doesn't decrypt.
  static const String vaultWrongPassword =
      "That Quark password doesn't unlock your vault.";

  /// Saving or deleting after the vault locked itself, which forgets its key.
  static const String vaultLocked =
      'Your vault locked itself. Unlock it and try again.';

  /// Setting up the vault with a password the account doesn't sign in with:
  /// the Quark re-confirms it and answers 403 (#3461).
  static const String vaultNotLoginPassword =
      "That isn't your Quark password. The vault opens with the password "
      'you sign in to Quark with.';

  /// Opening a vault restored onto new hardware with a password that is not
  /// the one it was backed up with. Nothing is sent to the Quark.
  static const String vaultWrongBackupPassword =
      "That isn't the Quark password this vault was backed up with.";

  /// The sign-in password offered when wrapping a restored vault again, which
  /// the Quark refused, or which was left blank. The stored vault is unchanged.
  static const String vaultRewrapWrongPassword =
      "That isn't your current Quark password. Your vault was not changed.";

  /// An import file over `VaultConfig.maxImportBytes`.
  static const String vaultImportTooLarge =
      'That file is too big to import. Import files can be up to 10 MB.';

  /// An entry whose encrypted form is over the Quark's 1 MiB limit (413).
  static const String vaultItemTooLarge =
      'That entry is too large to save. Shorten its notes and try again.';

  /// An entry updated with a stale `If-Match` tag because another device
  /// saved a newer version first (412, #3206).
  static const String vaultItemChanged =
      'This entry changed on another device. Refresh your vault and try again.';

  /// Face ID, Touch ID, or fingerprint enrollments changed on this device, so
  /// the cached vault key was invalidated and deleted (#3595, #3706).
  static const String vaultBiometricChanged =
      'Your fingerprints or face changed, so unlock with your Quark password '
      'once.';

  /// The vault was replaced from another device, so the cached biometric key
  /// no longer opens it and was deleted (#3595, #3706).
  static const String vaultBiometricStale =
      'Your vault changed on another device, so unlock with your Quark '
      'password once.';

  /// A biometric check failed (for example after too many unsuccessful tries)
  /// without invalidating the stored key (#3595).
  static const String vaultBiometricFailed =
      "Couldn't check your face or fingerprint. Try again, or use your Quark "
      'password instead.';

  /// Biometric unlock is unavailable on this device right now (#3595).
  static const String vaultBiometricUnavailable =
      "Face or fingerprint unlock isn't available on this device right now. "
      'Use your Quark password instead.';

  /// Turning on biometric unlock failed (#3595).
  static const String vaultBiometricEnableFailed =
      "Couldn't turn on face or fingerprint unlock on this device. Try again "
      'later.';

  /// Plain-language freshness notice when the native autofill copy of the
  /// vault is older than its staleness threshold (#3596, #3706).
  static String vaultAutofillStale(String formattedDate) =>
      'Last updated $formattedDate. Open Quark to refresh.';

  /// Saving a new login from Android autofill while signed out (#3602).
  static const String vaultAutofillSaveSignedOut =
      "You're signed out of Quark. Open Quark and sign in to save this login.";

  /// Saving a new login from Android autofill with an expired session (#3602).
  static const String vaultAutofillSaveSessionExpired =
      'Your Quark session expired. Open Quark and sign in again to save this '
      'login.';

  /// Saving a new login from Android autofill before a vault is set up (#3602).
  static const String vaultAutofillSaveNoVault =
      'Set up your vault in Quark before saving logins.';

  /// Saving a new login from Android autofill into a restored vault that still
  /// needs its backup and sign-in passwords in Quark (#3602).
  static const String vaultAutofillSaveRestoredVault =
      'Open Quark to finish unlocking your restored vault, then try again.';

  /// Saving a new login from Android autofill while the Quark is unreachable
  /// (#3602).
  static const String vaultAutofillSaveOffline =
      "Quark can't reach your server right now. Try again when you're "
      'connected.';

  /// Updating iOS QuickType login suggestions failed (#3599).
  static const String vaultAutofillQuickTypeUpdateFailed =
      "Couldn't list your logins above the keyboard on this phone. Try again "
      'later.';

  /// Removing iOS QuickType login suggestions failed (#3599).
  static const String vaultAutofillQuickTypeClearFailed =
      "Couldn't remove your logins from above the keyboard right now. Try "
      'turning the switch off again.';

  /// Plain-language error for turning iOS keyboard login suggestions on or
  /// off (#3599).
  static String vaultAutofillQuickType(
    Object? error, {
    required bool enabling,
  }) {
    if (error is MessageException) {
      return message(
        error,
        enabling
            ? 'show your logins above the keyboard'
            : 'remove your logins from above the keyboard',
      );
    }
    return enabling
        ? vaultAutofillQuickTypeUpdateFailed
        : vaultAutofillQuickTypeClearFailed;
  }

  /// Headline when the vault returned by the Quark looks older than what this
  /// device last verified (#3617, #3703).
  static const String vaultIntegrityRollbackHeadline =
      'Your vault looks older than it was';

  /// Plain-language detail for a vault that looks older than what this device
  /// last saw (#3617, #3703). Never uses technical jargon.
  static String vaultIntegrityRollbackDetail({
    String? formattedDate,
    bool manifestStripped = false,
  }) {
    if (manifestStripped) {
      return 'Your vault looks older than it was. Only continue if you '
          'restored it yourself. Your Quark sent a vault without its history '
          'check, which is older than what this device last saw.';
    }
    if (formattedDate != null && formattedDate.isNotEmpty) {
      return 'Your vault looks older than it was. Only continue if you '
          'restored it yourself. The entries shown here are from '
          '$formattedDate. If your Quark was restored from a backup, that '
          'explains it.';
    }
    return 'Your vault looks older than it was. Only continue if you restored '
        'it yourself. If your Quark was restored from a backup, that explains '
        'it.';
  }

  /// Headline when items served by the Quark disagree with what was saved
  /// (#3617, #3703).
  static const String vaultIntegrityTamperedHeadline =
      "Some entries in your vault don't match what was saved";

  /// Plain-language detail naming concrete counts of missing or altered
  /// entries (#3617, #3703).
  static String vaultIntegrityTamperedDetail({
    required int missingCount,
    required int changedCount,
    bool badManifest = false,
  }) {
    final parts = <String>[];
    if (missingCount == 1) {
      parts.add('1 saved entry is missing');
    } else if (missingCount > 1) {
      parts.add('$missingCount saved entries are missing');
    }
    if (changedCount == 1) {
      parts.add('1 looks different from what was saved');
    } else if (changedCount > 1) {
      parts.add('$changedCount look different from what was saved');
    }
    if (parts.isNotEmpty) {
      final joined = parts.join(' and ');
      final sentence = joined[0].toUpperCase() + joined.substring(1);
      return '$sentence. You can still view, copy, and export your entries, '
          'while saving changes is paused.';
    }
    if (badManifest) {
      return "Your Quark sent vault data that didn't pass its check. You can "
          'still view, copy, and export your entries, while saving changes is '
          'paused.';
    }
    return "Some entries in your vault don't match what was saved. You can "
        'still view, copy, and export your entries, while saving changes is '
        'paused.';
  }

  /// Headline when the Quark served a different set of entries for the exact
  /// version this device last checked (#3617, #3703).
  static const String vaultIntegrityForkHeadline =
      "Your vault doesn't match what this device last saved";

  /// Plain-language detail for a same-version vault mismatch (#3617, #3703).
  static const String vaultIntegrityForkDetail =
      'Your Quark sent a different set of entries for the same version this '
      'device last checked. You can still view, copy, and export your entries, '
      'while saving changes is paused.';

  /// Headline when the Quark served a vault encrypted under a different vault
  /// key than this device last trusted (#3617, #3703).
  static const String vaultIntegrityReplacedHeadline =
      'Your vault was replaced with a different one';

  /// Plain-language detail when the vault was replaced (#3617, #3703).
  static const String vaultIntegrityReplacedDetail =
      'If you started your vault over on another device, that explains it. '
      'You can still view, copy, and export your entries, while saving changes '
      'is paused.';

  /// Headline when this device's saved vault check was damaged or unreadable
  /// (#6035).
  static const String vaultIntegrityPinCorruptHeadline =
      "This device's saved vault check couldn't be verified";

  /// Plain-language detail when this device's saved vault check was damaged
  /// (#6035).
  static const String vaultIntegrityPinCorruptDetail =
      "The vault check saved on this device was damaged, so it couldn't "
      'confirm whether your vault changed. You can still view, copy, and '
      'export your entries, while saving changes is paused.';

  /// Headline when secure storage on this device could not read or save the
  /// local vault check (#6035).
  static const String vaultIntegrityPinStorageHeadline =
      "This device couldn't access your vault's saved check";

  /// Plain-language detail when secure storage could not read or save the
  /// local vault check (#6035).
  static const String vaultIntegrityPinStorageDetail =
      "Secure storage on this device couldn't read or save your vault check. "
      'You can still view, copy, and export your entries, while saving changes '
      'is paused until secure storage is available again.';

  /// Shown when saving or updating the local vault check in secure storage
  /// fails (#6035).
  static const String vaultIntegrityPinStorageFailed =
      "This device couldn't save your vault's safety check in secure storage. "
      'Check your device storage settings and try again.';

  /// Confirmation dialog body when replacing a damaged local vault check with
  /// the entries currently shown (#6035).
  static const String vaultIntegrityTrustCurrentBody =
      'Only continue if the entries shown in your vault look right. This '
      'device will save a new vault check for these entries and resume saving '
      'changes.';

  /// Confirmation dialog title for accepting a restored or differing vault
  /// version (#3617, #3703).
  static const String vaultIntegrityKeepVersionTitle = 'Keep this version?';

  /// Confirmation dialog body for accepting a restored or differing vault
  /// version (#3617, #3703).
  static const String vaultIntegrityKeepVersionBody =
      'Only continue if you restored your vault yourself. This device will '
      'treat the entries shown now as current and resume saving changes.';

  /// Action label for confirming a restored or differing vault version.
  static const String vaultIntegrityKeepVersionAction = 'Keep this version';

  /// Confirmation dialog title for adopting a replacement vault (#3617, #3703).
  static const String vaultIntegrityUseVaultTitle = 'Use this vault?';

  /// Confirmation dialog body for adopting a replacement vault (#3617, #3703).
  static const String vaultIntegrityUseVaultBody =
      'Only continue if you started your vault over on another device. This '
      'device will trust this vault and resume saving changes.';

  /// Action label for adopting a replacement vault.
  static const String vaultIntegrityUseVaultAction = 'Use this vault';

  /// Error copy when a write is attempted while an integrity warning pauses
  /// saving (#3617, #3703).
  static const String vaultWritesPaused =
      'Saving changes is paused until you review your vault.';

  /// Calm inline headline when one or more vault items could not be decrypted
  /// or use a newer layout (#3703).
  static String vaultUnopenableItems(int count) => count == 1
      ? "1 item couldn't be opened"
      : "$count items couldn't be opened";

  /// Supporting line for [vaultUnopenableItems].
  static const String vaultUnopenableItemsDetail =
      'Your other entries are still available to view, copy, and export.';

  /// Returned when the Quark requires a newer client to write to a vault
  /// (426, #3703).
  static const String vaultUpdateRequired =
      'Update the Quark app to save changes to your vault.';

  /// A vault request's failure: [vaultItemTooLarge] for a 413,
  /// [vaultItemChanged] for a 412, [vaultUpdateRequired] for a 426, else
  /// [message].
  static String vault(Object? error, String action) => switch (error) {
    ApiException(statusCode: 413) => vaultItemTooLarge,
    ApiException(statusCode: 412) => vaultItemChanged,
    ApiException(statusCode: 426) => vaultUpdateRequired,
    _ => message(error, action),
  };

  /// A named version that would take the file's history over the Quark's
  /// space for it, even with every automatic version gone (413, #2992).
  static const String versionHistoryFull =
      "This file's version history is full. Delete a named version to make "
      'room.';

  /// Saving a named version failed: [versionHistoryFull] for a 413, else
  /// [message].
  static String namedVersion(Object? error) => switch (error) {
    ApiException(statusCode: 413) => versionHistoryFull,
    _ => message(error, 'save the named version'),
  };

  /// Sending a chat message before any member has shared the channel's key
  /// with this account (#2418).
  static const String chatWaitingForKey =
      'Waiting for a member to share the key. Try again once they have.';

  /// A chat link to a channel that doesn't exist, or that this account isn't
  /// in (#2499). The Quark lists only the channels an account may open, so
  /// the two can't be told apart.
  static const String chatChannelNotFound =
      "That channel doesn't exist, or you aren't in it.";

  /// A chat channel name another channel already has, ignoring case — what
  /// the Quark's 409 means for creating or renaming a channel (#2422).
  static const String chatChannelNameTaken =
      'A channel with that name already exists. Pick another name.';

  /// A failed channel create or rename. A 409 gets [chatChannelNameTaken];
  /// the generic sentence would send the user to retry a name that will clash
  /// again. [action] is as in [message].
  static String chatChannel(Object? error, String action) =>
      error is ApiException && error.statusCode == 409
      ? chatChannelNameTaken
      : message(error, action);

  /// A household chat area name another area already has, ignoring case (#3560).
  static const String chatAreaNameTaken =
      'An area with that name already exists. Pick another name.';

  /// A failed household chat area create or rename. A 409 gets
  /// [chatAreaNameTaken]; anything else is as [message] words it for [action].
  static String chatArea(Object? error, String action) =>
      error is ApiException && error.statusCode == 409
      ? chatAreaNameTaken
      : message(error, action);

  /// An alias someone else in the anonymous channel already goes by (#2949).
  static const String chatAliasTaken =
      'Someone in this channel already goes by that name. Pick another one.';

  /// A failed alias change in an anonymous channel. A 409 gets
  /// [chatAliasTaken]; anything else is as [message] words it for [action].
  static String chatAlias(Object? error, String action) =>
      error is ApiException && error.statusCode == 409
      ? chatAliasTaken
      : message(error, action);

  /// A nickname that is somebody's username, nickname or alias (#5386). The
  /// Quark does not say which, and neither does this.
  static const String chatNicknameTaken =
      'That name is already in use. Pick another one.';

  /// A failed nickname change. A 409 gets [chatNicknameTaken]; anything else is
  /// as [message] words it for [action].
  static String chatNickname(Object? error, String action) =>
      error is ApiException && error.statusCode == 409
      ? chatNicknameTaken
      : message(error, action);

  /// A chat message too long to fit the Quark's 16 KiB cap once encrypted.
  static const String chatMessageTooLong =
      'That message is too long. Split it into shorter ones.';

  /// Status label for a chat message persisted in the durable outbox and
  /// waiting for a connection or its turn to send (#3702).
  static const String chatOutboxWaiting = 'Waiting to send';

  /// Delivery mark shown on a message once the Quark stores it (#3702).
  static const String chatOutboxSent = 'Sent';

  /// Delivery mark shown on a failed message that can be retried by tapping
  /// (#3702).
  static const String chatOutboxFailedTapToRetry =
      "Couldn't send. Tap to try again";

  /// Status label while an outbox entry's HTTP request is in flight (#3702).
  static const String chatOutboxSending = 'Sending…';

  /// Status label while an outbox entry is uploading one or more attachments
  /// (#3702).
  static String chatOutboxUploadingAttachment({int? percent}) => percent == null
      ? 'Uploading attachment…'
      : 'Uploading attachment ($percent%)…';

  /// Delivery mark on a delayed message whose send time differed from when it
  /// was written by more than one minute (#3702).
  static String chatOutboxSentDelayed(String writtenClock, String sentClock) =>
      'Written $writtenClock · Sent $sentClock';

  /// Status label for a chat message scheduled on-device to deliver at [when]
  /// (#5499).
  static String chatOutboxScheduledFor(String when) => 'Scheduled for $when';

  /// Delivery mark shown when a scheduled message could not send at its
  /// scheduled time (for example while the device was offline) and sent at the
  /// next opportunity (#5499).
  static String chatScheduledSentLate(
    String scheduledClock,
    String sentClock,
  ) => 'Scheduled $scheduledClock · Sent $sentClock';

  /// Summary badge shown on the offline banner when [count] messages are
  /// waiting to send (#3702).
  static String chatOutboxPendingSummary(int count) =>
      count == 1 ? '1 waiting to send' : '$count waiting to send';

  /// Shown when an attachment exceeds the Quark's 4 GiB limit (#3702).
  static const String chatOutboxAttachmentTooLarge =
      'That file is too large to send. Attachments can be at most 4 GB.';

  /// Shown on web when an attachment exceeds the browser `sessionStorage`
  /// offline queue budget (#3702).
  static const String chatOutboxAttachmentTooLargeWeb =
      'That file is too large to queue offline in a browser. Connect to your '
      'Quark to send it.';

  /// Shown when a message tries to attach more than 10 files (#3702).
  static const String chatOutboxTooManyAttachments =
      'You can attach at most 10 files to one message.';

  /// Shown when the device does not have enough free storage space to copy a
  /// queued attachment (#3702).
  static const String chatOutboxLowDisk =
      'Not enough free space on this device to save that attachment for '
      'sending.';

  /// Shown when a staged attachment file was deleted or cannot be read when
  /// the outbox tries to upload it (#3702).
  static const String chatOutboxAttachmentMissing =
      'The attached file is no longer on this device.';

  /// Shown when the user tries to save an edit to a queued message that
  /// already began sending (#3702).
  static const String chatOutboxEditAlreadySent =
      'That message has already started sending.';

  /// Plain-language failure copy for each [ChatOutboxFailureKind] (#3702).
  static String chatOutboxFailure(ChatOutboxFailureKind kind) => switch (kind) {
    ChatOutboxFailureKind.tooLong => chatMessageTooLong,
    ChatOutboxFailureKind.noPermission =>
      "You can't send messages in this channel anymore.",
    ChatOutboxFailureKind.channelGone => 'This channel is no longer available.',
    ChatOutboxFailureKind.expired => 'This message waited too long to send.',
    ChatOutboxFailureKind.attachmentMissing => chatOutboxAttachmentMissing,
    ChatOutboxFailureKind.attachmentTooLarge => chatOutboxAttachmentTooLarge,
    ChatOutboxFailureKind.lowDisk => chatOutboxLowDisk,
    ChatOutboxFailureKind.conflict ||
    ChatOutboxFailureKind.permanent => chatOutboxFailedTapToRetry,
  };

  /// Status line for a queued outbox message held because one or more channel
  /// members have an unverified encryption key change (#2748, #3702).
  static String chatOutboxPausedKeyMismatch(List<String> memberNames) =>
      memberNames.length == 1
      ? "Paused until you review ${memberNames.first}'s encryption key."
      : 'Paused until you review the changed encryption keys.';

  /// Status line for a queued outbox message held while waiting for a channel
  /// key (#3702).
  static const String chatOutboxPausedWaitingForKey =
      'Waiting for the channel key before sending.';

  /// Status line for a queued outbox message held while chat is locked (#3702).
  static const String chatOutboxPausedLocked = 'Unlock your messages to send.';

  /// Shown when enqueuing another offline message would exceed the outbox cap
  /// (#3702).
  static const String chatOutboxFull =
      'Too many messages are waiting to send. Wait until you reconnect or '
      'discard some first.';

  /// Banner shown in Chat when the Quark cannot be reached (#3702).
  static const String chatOfflineBanner =
      "Can't reach your Quark. Messages you send will wait until you "
      'reconnect.';

  /// Banner shown in Chat when the Quark cannot be reached and the channels
  /// or messages on screen are the ones kept on this device (#5430).
  static const String chatOfflineShowingSaved =
      "Can't reach your Quark. Showing messages saved on this device. "
      'Messages you send will wait until you reconnect.';

  /// Supporting line on the web app explaining the tab-scoped `sessionStorage`
  /// outbox boundary (#3702).
  static const String chatOfflineWebNotice =
      'Messages you send while offline will send when you reconnect, as long '
      'as this tab stays open.';

  /// Shown when the platform keystore or browser storage cannot persist queued
  /// messages across app restarts (#3702).
  static const String chatOutboxStorageUnavailable =
      "Messages you send while offline won't survive closing the app.";

  /// A poll whose question and options don't fit the Quark's 16 KiB cap
  /// once encrypted (#3894).
  static const String chatPollTooLong =
      'That poll is too long. Shorten the question or its options.';

  /// An event planned from a chat channel that reached Calendar while its
  /// post did not (#5639).
  static const String chatPlanNotPosted =
      "The event is in Calendar, but it couldn't be posted here. Try again.";

  /// A written poll answer that doesn't fit the 4 KiB every answer is padded
  /// to (#3894).
  static const String chatPollAnswerTooLong =
      'That answer is too long. Shorten it and try again.';

  /// A sign-in the Quark refused with a 401.
  ///
  /// The same sentence for a wrong password and an unknown username, so the
  /// copy does not say which. The login page may rephrase it to name the
  /// Quark, or to say the Quark is not set up yet (#2105).
  static const String invalidCredentials = 'Invalid username or password.';

  /// A 6-digit TOTP authenticator code that did not match or was already used
  /// during sign-in, setup verification, or disable confirmation (#1341).
  static const String invalidTotpCode =
      'That authenticator code is invalid or expired. Try the next code.';

  /// Trying to start or verify TOTP setup when it is already enabled (#1341).
  static const String totpAlreadyEnabled =
      'Two-factor authentication is already enabled on this account.';

  /// Trying to disable TOTP when it is not currently enabled (#1341).
  static const String totpNotEnabled =
      'Two-factor authentication is not enabled on this account.';

  /// Re-confirming the account's current password for a sensitive action (such
  /// as creating a reading app password) failed with `incorrect password`.
  static const String wrongPasswordToConfirm =
      "Your current password isn't right.";

  /// Creating a device password when the account already holds the maximum of
  /// 20 active passwords, counted across reading and music apps (#4921).
  static const String tooManyDevicePasswords =
      'You already have 20 passwords for reading and music apps, the most '
      'an account can keep. Remove one before adding another.';

  /// Submitting an empty or invalid device label for a reading or music app
  /// password (#4921).
  static const String invalidDevicePasswordLabel =
      'Enter a device name up to 64 characters.';

  /// A 401 from a Quark the status probe said has no owner account yet.
  ///
  /// There is nothing to mistype a password for, so the credentials sentence
  /// would send the user to retry a sign-in that cannot succeed.
  static const String quarkNotSetUp =
      "This Quark isn't set up yet. Create the owner account before "
      'signing in.';

  /// A 401 that names the Quark which refused the password.
  ///
  /// [hostLabel] is `Name (address)` when the saved host has a name, and the
  /// address alone when it does not. Signing in to the wrong Quark then reads
  /// as that Quark refusing the password, not as a typo on the one the user
  /// meant (#2105).
  static String invalidCredentialsOn(String hostLabel) =>
      'Invalid username or password on $hostLabel.';

  /// Requesting an account from a Quark that is not taking requests, which it
  /// answers with a 404.
  static const String accessRequestsOff =
      "This Quark isn't taking account requests right now.";

  /// A username a new account can't have. The Quark refuses it with a 400.
  static const String invalidUsername =
      'Use up to 32 lowercase letters, numbers, dots, dashes or underscores, '
      'starting with a letter or number.';

  /// A device name the Quark can't take. It refuses one with a 400 (#2344).
  static const String invalidHostname =
      'Use 1 to 63 lowercase letters, numbers or hyphens, with at least one '
      'letter and no hyphen at the start or end.';

  /// Adding an account to a group, which the Quark refuses with a 404 when
  /// the account can't sign in: waiting for approval, turned off, or gone.
  static const String cannotJoinGroup =
      "That account can't join a group. Only accounts that can sign in can be "
      'added.';

  /// A picture over the Quark's 10 MiB limit, for a profile or a household
  /// emoji (#5366), which it refuses with a 413. The app checks the size
  /// first, so most never leave the device.
  static const String pictureTooLarge =
      'That picture is larger than 10 MB. Pick a smaller one.';

  /// [pictureTooLarge], for a profile picture.
  static const String avatarTooLarge = pictureTooLarge;

  /// Why a household emoji (#5366) can't be called [name], or null when it
  /// can. A built-in shortcode always means the built-in emoji, so the app
  /// never gives one away; [isTaken] says whether the household has the name.
  static String? emojiName(String name, {required bool isTaken}) {
    if (!ChatEmojis.isHouseholdName(name)) {
      return 'Use 2 to 32 lowercase letters, numbers, dashes or underscores.';
    }
    final builtIn = ChatEmojis.lookup(name);
    if (builtIn != null) {
      return ':$name: is already $builtIn. Pick another name.';
    }
    return isTaken ? 'There is already an emoji with that name.' : null;
  }

  /// A profile picture the Quark couldn't read as an image, a 400.
  static const String avatarNotImage =
      "That file isn't a picture your Quark can read. Try a JPEG, PNG, WebP "
      'or HEIC.';

  /// A failed profile picture change. A 413 gets [avatarTooLarge] and a 400
  /// [avatarNotImage]; the rest is as in [message].
  static String avatar(Object? error, String action) => switch (error) {
    ApiException(statusCode: 413) => avatarTooLarge,
    ApiException(statusCode: 400) => avatarNotImage,
    _ => message(error, action),
  };

  /// Books a rename of an author (#5230) left because the reader can only read
  /// them, all of the author's when [all].
  static String booksNotRenamed(int count, {bool all = false}) => switch (all) {
    true => "These books are in folders you can't change.",
    false when count == 1 => "1 book is in a folder you can't change.",
    false => "$count books are in folders you can't change.",
  };

  /// A picture chosen as a book's cover (#5229) that the Quark refuses with a
  /// 413 for its size in bytes or in pixels.
  static const String bookCoverTooLarge =
      'That picture is too large for a cover. Pick a smaller one.';

  /// A failed cover change: [bookCoverTooLarge] for a 413 and [avatarNotImage]
  /// for a 415, else [message].
  static String bookCover(Object? error, String action) => switch (error) {
    ApiException(statusCode: 413) => bookCoverTooLarge,
    ApiException(statusCode: 415) => avatarNotImage,
    _ => message(error, action),
  };

  /// An admin restarted the Quark from Settings, and it never answered again
  /// before the section stopped waiting (#4019).
  static const String restartDidNotFinish =
      "Quark didn't come back after restarting. Check that it's running on "
      'the device, then reload this page.';

  /// An admin restarted the device, and it was not back, or the update it was
  /// finishing still wasn't, when the page stopped waiting (#5276).
  static const String deviceRestartDidNotFinish =
      "The device hasn't finished restarting. Check that it's plugged in and "
      'turned on, then reload this page.';

  /// The Quark answered, and what it said maps to copy worth the difference.
  /// Anything unmapped falls back to [couldNot] — a vague-but-true sentence
  /// beats a guess about a status the backend may not even return.
  /// A daily reading goal outside 1 through 1440 minutes (#4919).
  static const String dailyReadingGoalRange =
      'Enter a whole number from 1 to 1440 minutes, or leave blank to turn off.';

  /// A yearly reading goal outside 1 through 1000 books (#4919).
  static const String yearlyReadingGoalRange =
      'Enter a whole number from 1 to 1000 books, or leave blank to turn off.';

  static String _forStatus(int statusCode, String action) =>
      switch (statusCode) {
        401 => sessionExpired,
        403 => "You don't have permission to $action.",
        404 => "Couldn't $action — it's no longer there.",
        409 =>
          "Couldn't $action — it changed while you were working. Try again.",
        410 => "Couldn't $action — that link has expired.",
        429 => 'Too many requests. Wait a moment and try again.',
        501 => "Your Quark doesn't support that yet.",
        503 => 'Your Quark is busy. Try again in a moment.',
        _ when statusCode >= 500 => 'Your Quark ran into a problem. Try again.',
        _ => couldNot(action),
      };
}

/// A failure whose text was written for a user to read.
///
/// Throw this from a service when the message itself is the useful part —
/// "Invalid username or password." — and [Errors.message] will pass it
/// through untouched. Everything else should be an [ApiException] or a plain
/// [Exception], whose text is for logs only.
class MessageException implements Exception {
  final String message;
  const MessageException(this.message);

  @override
  String toString() => message;
}

/// A restore from a backup drive the Quark turned away before writing
/// anything (#5393). [Errors.driveRestore] writes the sentence for [code].
class DriveRestoreRefusedException implements Exception {
  /// Creates a refusal with the Quark's [code].
  const DriveRestoreRefusedException(
    this.code, {
    this.serverMessage,
    this.requiredQuarkVersion,
    this.neededBytes,
    this.freeBytes,
    this.earlierRuns = const [],
  });

  /// The Quark's reason: `wrong_backup_key`, `backup_from_newer_version`,
  /// `no_complete_backup` and the rest of `POST /setup/backup-drives/inspect`.
  final String code;

  /// The Quark's own sentence, written for a person to read.
  final String? serverMessage;

  /// The release that made a backup this Quark is too old for.
  final String? requiredQuarkVersion;

  /// How much room the backup's files need, and how much there is.
  final int? neededBytes, freeBytes;

  /// The names of the other backups on the drive, when the one asked for
  /// could not be read.
  final List<String> earlierRuns;

  @override
  String toString() => 'DriveRestoreRefusedException($code)';
}

/// Why the Quark refused to follow a calendar's link (#4885).
enum FollowRefusal {
  /// The link answered, but not with a calendar.
  notACalendar,

  /// The link could not be read: no answer, an error status, or a name
  /// that does not resolve.
  unreachable,

  /// The link points at a private, loopback or link-local address.
  homeNetwork,

  /// The text is not an http, https or webcal link.
  notALink,

  /// The calendar is over the Quark's size cap.
  tooLarge,

  /// The household already follows that link.
  alreadyFollowed,

  /// The account follows as many calendars as it may.
  tooMany,
}

/// The Quark refused to follow a calendar's link, for [reason].
/// [Errors.message] words it through [Errors.followRefused].
class FollowCalendarRefused extends ApiException {
  const FollowCalendarRefused(super.statusCode, this.reason, [super.context]);

  /// Why it was refused.
  final FollowRefusal reason;

  @override
  String toString() => 'FollowCalendarRefused($statusCode, ${reason.name})';
}

/// The Quark answered with a non-success status.
///
/// Carries the code so [Errors.message] can say something specific. The
/// [toString] is for `debugPrint` and crash logs, never for the UI.
class ApiException implements Exception {
  final int statusCode;

  /// What the caller was requesting, for logs — `'load photos'`.
  final String? context;

  const ApiException(this.statusCode, [this.context]);

  @override
  String toString() =>
      'ApiException($statusCode)${context == null ? '' : ': $context'}';
}

/// Non-2xx response from posting a chat message (#3702).
///
/// Preserves the HTTP [statusCode], any parsed `Retry-After` delay (present on
/// channel slow-mode 429s, absent on per-account rate-limit 429s), and the
/// Quark's user-facing `error` sentence so `ChatOutboxController` classifies
/// transient vs permanent failures accurately while `Errors.message` still
/// renders the server's plain copy.
class ChatPostException extends ApiException {
  /// Creates a chat post failure for [statusCode].
  const ChatPostException(
    int statusCode, {
    this.retryAfter,
    this.serverMessage,
    String? context,
  }) : super(statusCode, context);

  /// Parsed `Retry-After` duration from a slow-mode 429, or null.
  final Duration? retryAfter;

  /// The Quark's own `error` text when it sent one, or null.
  final String? serverMessage;

  @override
  String toString() =>
      'ChatPostException($statusCode'
      '${retryAfter == null ? '' : ', retryAfter=${retryAfter!.inSeconds}s'})'
      '${context == null ? '' : ': $context'}';
}

/// A 404 the Quark sent because the request named a drive it does not have:
/// one that was unplugged after the link to its file was made (#3981).
/// [Errors.message] says so in place of "it's no longer there".
class DriveNotConnected extends ApiException {
  const DriveNotConnected([String? context]) : super(404, context);

  @override
  String toString() =>
      'DriveNotConnected${context == null ? '' : ': $context'}';
}

/// A 500 the Quark sent because a read or write on the drive failed with a
/// device I/O error (#5953): the drive stopped responding while still mounted,
/// or the file sits on an unreadable block. [Errors.message] says so in place
/// of "Your Quark ran into a problem. Try again."
class DriveNotResponding extends ApiException {
  const DriveNotResponding([String? context]) : super(500, context);

  @override
  String toString() =>
      'DriveNotResponding${context == null ? '' : ': $context'}';
}

/// The Quark's `error` text when a drive operation fails with an I/O error
/// (`storageutil.ErrDeviceIO`, #5953).
const String storageDeviceNotRespondingText = 'storage device not responding';

/// Whether the Quark refused a request with [statusCode] and [body] because
/// its `serial` names no attached drive: the 404 carrying
/// `fileutil.ErrNoDevice`'s text, which every files route answers with.
bool isNoDeviceRefusal(int statusCode, String body) =>
    statusCode == 404 && serverErrorText(body) == 'storage device not found';

/// Whether the Quark failed a request with [statusCode] and [body] because
/// the storage device returned an I/O error (#5953): the 500 carrying
/// `storageutil.ErrDeviceIO`'s text.
bool isDeviceIoRefusal(int statusCode, String body) =>
    statusCode == 500 &&
    serverErrorText(body) == storageDeviceNotRespondingText;

/// Throws for a refused request about a file on the Quark: a
/// [DriveNotConnected] when [body] says the file's drive is not attached, a
/// [DriveNotResponding] when the drive failed with an I/O error, and an
/// [ApiException] carrying [statusCode] otherwise. [context] is for logs only.
Never throwFileApiError(int statusCode, String body, String context) {
  if (isNoDeviceRefusal(statusCode, body)) {
    throw DriveNotConnected(context);
  }
  if (isDeviceIoRefusal(statusCode, body)) {
    throw DriveNotResponding(context);
  }
  throw ApiException(statusCode, context);
}

/// A 422 the Quark sent about a video that is there but can't be read or cut,
/// with the cause it named (#3423). [Errors.transcode] and [Errors.trim] word
/// each [reason] the same way, whichever request was refused.
class VideoRefusal extends ApiException {
  /// The `reason` code: `unsupported_format`, `damaged`, `fragmented`,
  /// `cannot_trim`, or null when the Quark named none.
  final String? reason;

  const VideoRefusal(this.reason, [String? context]) : super(422, context);

  @override
  String toString() =>
      'VideoRefusal($reason)${context == null ? '' : ': $context'}';
}

/// Throws for a refused request about a video: a [VideoRefusal] carrying the
/// `reason` in a 422's [body], an [ApiException] for any other status.
Never throwVideoApiError(int statusCode, String body, String context) {
  if (statusCode != 422) throw ApiException(statusCode, context);
  Object? reason;
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) reason = decoded['reason'];
  } on FormatException {
    reason = null;
  }
  throw VideoRefusal(
    reason is String && reason.isNotEmpty ? reason : null,
    context,
  );
}

/// A 422 the Quark sent about a book the reader cannot show, with the code
/// it named (#4839). [Errors.message] words it through [Errors.bookRefusal].
class BookRefusal extends ApiException {
  /// Why the book cannot be shown.
  final BookRefusalCode code;

  const BookRefusal(this.code, [String? context]) : super(422, context);

  @override
  String toString() =>
      'BookRefusal(${code.name})${context == null ? '' : ': $context'}';
}

/// Throws for a refused request about a book: a [BookRefusal] for a 422
/// carrying a refusal `code` in its [body], and otherwise what
/// [throwFileApiError] throws.
Never throwBookApiError(int statusCode, String body, String context) {
  if (statusCode == 422) {
    Object? code;
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) code = decoded['code'];
    } on FormatException {
      code = null;
    }
    throw BookRefusal(
      BookRefusalCode.parse(code) ?? BookRefusalCode.malformed,
      context,
    );
  }
  throwFileApiError(statusCode, body, context);
}

/// Throws the right exception for a response the Quark refused: its own
/// message when it sent one, its status code otherwise.
///
/// The Quark's `error` field is hand-written copy, never a Go error's text, so
/// it is safe to put in front of a user — [Errors.message] tidies it into a
/// sentence. [context] is for logs only.
Never throwApiError(int statusCode, Object? serverMessage, String context) {
  if (serverMessage is String && serverMessage.trim().isNotEmpty) {
    throw MessageException(serverMessage.trim());
  }
  throw ApiException(statusCode, context);
}

/// The Quark's `error` field from a refusal's [body], for [throwApiError], or
/// null when the body is not a JSON object carrying one. A reverse proxy's HTML
/// error page, an empty body or a bare JSON string is not an error to decode:
/// the status alone is the answer (#3725).
///
/// [orMessage] also reads a `message` field when there is no `error`, which
/// the auth routes send.
Object? serverErrorText(String body, {bool orMessage = false}) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    return decoded['error'] ?? (orMessage ? decoded['message'] : null);
  } on FormatException {
    return null;
  }
}
