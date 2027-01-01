// cspell:ignore EFGH IJKL MNOP QRST UVWX
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/chat_room_media.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  test('Errors.message sanitizes thrown objects and maps statuses', () {
    final leaky = Exception(
      'ClientException with SocketException: Connection refused (OS Error: '
      'Connection refused, errno = 61), address = quark.local, port = 51457',
    );
    final sanitized = Errors.message(leaky, 'load remote access status');
    expect(sanitized, "Couldn't load remote access status.");
    expect(sanitized, isNot(contains('SocketException')));
    expect(sanitized, isNot(contains('errno')));

    expect(
      isDeviceIoRefusal(500, '{"error":"storage device not responding"}'),
      isTrue,
    );
    expect(isDeviceIoRefusal(500, '{"error":"other"}'), isFalse);
    expect(
      isDeviceIoRefusal(404, '{"error":"storage device not responding"}'),
      isFalse,
    );
    expect(
      () => throwFileApiError(
        500,
        '{"error":"storage device not responding"}',
        'create folder',
      ),
      throwsA(isA<DriveNotResponding>()),
    );

    final cases = <(Object?, String, Matcher)>[
      (
        http.ClientException('Connection refused'),
        'load',
        equals(quarkDisconnectedInline),
      ),
      (TimeoutException('no answer'), 'load', equals(quarkDisconnectedInline)),
      (
        const ApiException(403),
        'delete the album',
        equals("You don't have permission to delete the album."),
      ),
      (const ApiException(404), 'open the file', contains('no longer there')),
      (
        const ApiException(500),
        'save the document',
        equals('Your Quark ran into a problem. Try again.'),
      ),
      (
        const DriveNotConnected('stat'),
        'open the file',
        equals(Errors.driveNotConnected),
      ),
      (
        const DriveNotResponding('mkdir'),
        'create the folder',
        equals(Errors.driveNotResponding),
      ),
      (
        const ApiException(401),
        'save the document',
        equals(Errors.sessionExpired),
      ),
      // Chat writes are rate limited per account (#2485).
      (
        const ApiException(429),
        'send the message',
        equals('Too many requests. Wait a moment and try again.'),
      ),
      (
        const UnauthorizedException(),
        'load your files',
        equals(Errors.sessionExpired),
      ),
      (
        const ApiException(418),
        'brew the coffee',
        equals("Couldn't brew the coffee."),
      ),
      (
        const MessageException('server busy, please retry'),
        'load your photos',
        equals('Server busy, please retry.'),
      ),
      (
        const MessageException('Invalid credentials.'),
        'x',
        equals('Invalid credentials.'),
      ),
      (null, 'upload cat.jpg', equals("Couldn't upload cat.jpg.")),
    ];
    for (final (error, action, matcher) in cases) {
      expect(
        Errors.message(error, action),
        matcher,
        reason: '$error / $action',
      );
    }

    for (final (error, expected) in [
      (const ApiException(409), Errors.chatPinLimitReached),
      (
        const MessageException(
          'This channel already has 25 pinned messages. Unpin one to add another.',
        ),
        Errors.chatPinLimitReached,
      ),
      (
        const ApiException(403),
        "You don't have permission to pin the message.",
      ),
    ]) {
      expect(
        Errors.chatPin(error, 'pin the message'),
        expected,
        reason: '$error',
      );
    }
  });

  test('domain error mappers handle specific statuses and delegate the rest', () {
    final cases = <(String, String, String)>[
      // backupRun
      (
        Errors.backupRun(const ApiException(404), 'restore the files'),
        Errors.noBackupsYet,
        'backupRun 404',
      ),
      (
        Errors.backupRun(const ApiException(409), 'delete the backup'),
        Errors.backupDriveBusy,
        'backupRun 409',
      ),
      (
        Errors.backupRun(const MessageException('no such run'), 'x'),
        'No such run.',
        'backupRun message',
      ),
      // backupFailed
      (
        Errors.backupFailed(
          'not enough space on Backup A for this backup: delete old backups '
          'or use a bigger drive',
        ),
        'Not enough space on Backup A for this backup: delete old backups or '
            'use a bigger drive.',
        'backupFailed space',
      ),
      (
        Errors.backupFailed('copy a.txt: input/output error'),
        "The backup didn't finish. Try again.",
        'backupFailed diagnostic',
      ),
      (
        Errors.backupFailed(null),
        "The backup didn't finish. Try again.",
        'backupFailed null',
      ),
      // restore
      (
        Errors.restore(const ApiException(409), 'restore the item'),
        Errors.restoreConflict,
        'restore 409',
      ),
      (
        Errors.restore(const ApiException(404), 'restore the item'),
        Errors.message(const ApiException(404), 'restore the item'),
        'restore 404',
      ),
      (
        Errors.restore(Exception('boom'), 'restore the item'),
        "Couldn't restore the item.",
        'restore fallback',
      ),
      // selection (#4154)
      (
        Errors.selection(
          const ApiException(500),
          (p) => 'download $p',
          failed: 3,
          total: 50,
        ),
        "Couldn't download 3 of 50 photos. Your Quark ran into a problem. Try again.",
        'selection partial',
      ),
      (
        Errors.selection(
          const ApiException(403),
          (p) => 'download $p',
          failed: 2,
          total: 2,
        ),
        "You don't have permission to download the 2 photos.",
        'selection 403',
      ),
      (
        Errors.selection(
          Exception('x'),
          (p) => 'download $p',
          failed: 1,
          total: 1,
        ),
        "Couldn't download the photo.",
        'selection single',
      ),
      // album & autoAdd
      (
        Errors.album(const ApiException(409), 'rename the album'),
        "There's already an album with that name here.",
        'album 409',
      ),
      (
        Errors.album(
          const MessageException(Errors.albumNameHasSlash),
          'create the album',
        ),
        "Album names can't contain a slash.",
        'album slash',
      ),
      (
        Errors.album(const ApiException(403), 'rename the album'),
        Errors.message(const ApiException(403), 'rename the album'),
        'album 403',
      ),
      (
        Errors.autoAdd(const ApiException(409), 'save the rule'),
        Errors.album(const ApiException(409), 'save the rule'),
        'autoAdd 409',
      ),
      (
        Errors.autoAdd(const ApiException(500), 'save the rule'),
        Errors.album(const ApiException(500), 'save the rule'),
        'autoAdd 500',
      ),
      // photoTag
      (
        Errors.photoTag(const ApiException(409), 'rename the tag'),
        'You already have a tag with that name.',
        'photoTag 409',
      ),
      (
        Errors.photoTag(
          const MessageException('you can have at most 1,000 tags'),
          'tag the photos',
        ),
        'You can have at most 1,000 tags.',
        'photoTag message',
      ),
      for (final action in [
        'tag the photos',
        'rename the tag',
        'remove the tag',
        'load your tags',
      ])
        (
          Errors.photoTag(const ApiException(500), action),
          Errors.message(const ApiException(500), action),
          'photoTag 500 $action',
        ),
      // transcode & trim
      (
        Errors.transcode(const ApiException(422)),
        Errors.unreadableVideo,
        'transcode 422',
      ),
      (
        Errors.transcode(const ApiException(500)),
        Errors.transcodeNotQueued,
        'transcode 500',
      ),
      (
        Errors.transcode(const ApiException(403)),
        "You can't save files in that folder.",
        'transcode 403',
      ),
      for (final status in [404, 501])
        (
          Errors.transcode(ApiException(status)),
          Errors.message(ApiException(status), 'convert the video'),
          'transcode $status',
        ),
      (Errors.trim(const ApiException(422)), Errors.cantTrimVideo, 'trim 422'),
      for (final status in [404, 500])
        (
          Errors.trim(ApiException(status)),
          Errors.message(ApiException(status), 'trim the video'),
          'trim $status',
        ),
      // importPowerPoint
      (
        Errors.importPowerPoint(const ApiException(400)),
        Errors.unreadablePowerPoint,
        'pptx 400',
      ),
      (
        Errors.importPowerPoint(const ApiException(403)),
        Errors.cantSaveInFolder,
        'pptx 403',
      ),
      for (final error in [const ApiException(404), Exception('boom')])
        (
          Errors.importPowerPoint(error),
          Errors.message(error, 'import the presentation'),
          'pptx $error',
        ),
      // chartData
      (
        Errors.chartData(ArgumentError('too big')),
        Errors.chartTooLarge,
        'chartData range',
      ),
      (
        Errors.chartData(Exception('x')),
        "Couldn't update the chart.",
        'chartData fallback',
      ),
      (Errors.chartValueNotNumber, 'Enter a number.', 'chartValueNotNumber'),
      // jobs
      (
        Errors.retryJob(const ApiException(403)),
        "You can't save files in that folder.",
        'retryJob 403',
      ),
      (
        Errors.retryJob(const ApiException(409)),
        "That job can't be retried.",
        'retryJob 409',
      ),
      (
        Errors.retryJob(const ApiException(422)),
        'The file this job used is missing or can no longer be read.',
        'retryJob 422',
      ),
      (
        Errors.retryJob(const ApiException(404)),
        'That job no longer exists.',
        'retryJob 404',
      ),
      (
        Errors.retryJob(Exception('boom')),
        "Couldn't retry the job.",
        'retryJob fallback',
      ),
      (
        Errors.cancelJob(const ApiException(403)),
        "You don't have permission to cancel the job.",
        'cancelJob 403',
      ),
      // photoEdit
      (
        Errors.photoEdit(const ApiException(415), 'save the photo'),
        Errors.photoEditUnsupportedFormat,
        'photoEdit 415',
      ),
      (
        Errors.photoEdit(const ApiException(413), 'save the photo'),
        Errors.photoEditTooLarge,
        'photoEdit 413',
      ),
      (
        Errors.photoEdit(const ApiException(403), 'save the photo'),
        Errors.message(const ApiException(403), 'save the photo'),
        'photoEdit 403',
      ),
      // bluetooth (#5466)
      (
        Errors.bluetooth(ApiException(429, 'x'), 'find speakers'),
        Errors.message(ApiException(429, 'x'), 'find speakers'),
        'bluetooth 429',
      ),
    ];

    for (final (actual, expected, label) in cases) {
      expect(actual, expected, reason: label);
    }

    final autoAddInvalid = Errors.autoAdd(
      const ApiException(400),
      'save the rule',
    );
    expect(autoAddInvalid, Errors.autoAddRuleInvalid);
    expect(autoAddInvalid, allOf(contains('dates'), contains('tags')));
    expect(
      Errors.transcodeNotQueued,
      isNot(Errors.message(const ApiException(500), 'convert the video')),
    );
    expect(Errors.chartTooLarge, contains('50 series'));
    expect(Errors.chartPasteNoTable, contains('spreadsheet'));
    final bt409 = Errors.bluetooth(ApiException(409, 'x'), 'pair the speaker');
    expect(
      bt409,
      allOf(
        startsWith("Couldn't pair the speaker."),
        contains('Bluetooth is busy or off'),
      ),
    );
    expect(
      Errors.bluetooth(ApiException(404, 'x'), 'pair the speaker'),
      contains('hold its Bluetooth button'),
    );
  });

  group('video refusals (#3423)', () {
    test('container, codec and unplayable copy', () {
      final container = Errors.unsupportedVideoContainer('.TS');
      expect(container, allOf(contains('.TS'), contains('Download')));
      expect(container.toLowerCase(), isNot(contains('codec')));
      expect(Errors.unsupportedVideoCodec.toLowerCase(), contains('codec'));
      expect(Errors.unsupportedVideoCodec, contains('Download'));
      expect(Errors.unplayableMedia.toLowerCase(), isNot(contains('codec')));
    });

    // #6089: the format sentence says where the video can't play, never
    // "in-browser" on a phone, and what to do next.
    test('format copy names where it cannot play and what to do', () {
      final browser = Errors.unsupportedVideoFormat('.WMV', isBrowser: true);
      expect(browser, allOf(contains('.WMV'), contains('web browser')));
      expect(browser, contains('Download it'));
      final phone = Errors.unsupportedVideoFormat(
        '.AVI',
        isBrowser: false,
        platform: TargetPlatform.android,
      );
      expect(phone, allOf(contains('.AVI'), contains('this phone')));
      expect(phone, contains('Download it'));
      expect(phone.toLowerCase(), isNot(contains('browser')));
      final computer = Errors.unsupportedVideoFormat(
        '.MPG',
        isBrowser: false,
        platform: TargetPlatform.windows,
      );
      expect(computer, contains('this computer'));
      for (final copy in [browser, phone, computer]) {
        expect(copy.toLowerCase(), isNot(contains('codec')));
      }
    });

    test(
      'parses 422 body into VideoRefusal and maps each reason distinctly',
      () {
        expect(
          () => throwVideoApiError(
            422,
            '{"error":"probe x: sprocket: corrupt file","reason":"damaged"}',
            'trim',
          ),
          throwsA(
            isA<VideoRefusal>()
                .having((e) => e.reason, 'reason', 'damaged')
                .having((e) => e.statusCode, 'statusCode', 422),
          ),
        );
        expect(
          () => throwVideoApiError(404, '{"error":"video not found"}', 'trim'),
          throwsA(
            isA<ApiException>()
                .having((e) => e.statusCode, 'statusCode', 404)
                .having((e) => e is VideoRefusal, 'is VideoRefusal', isFalse),
          ),
        );

        for (final reason in ['unsupported_format', 'damaged']) {
          for (final message in [
            Errors.transcode(VideoRefusal(reason)),
            Errors.trim(VideoRefusal(reason)),
            Errors.retryJob(VideoRefusal(reason)),
          ]) {
            expect(message, isNot(contains('no longer')));
            expect(message, isNot(contains('moved or deleted')));
          }
          expect(
            Errors.transcode(VideoRefusal(reason)),
            Errors.trim(VideoRefusal(reason)),
          );
          expect(
            Errors.retryJob(VideoRefusal(reason)),
            Errors.transcode(VideoRefusal(reason)),
          );
        }

        final byReason = {
          for (final reason in [
            'unsupported_format',
            'damaged',
            'fragmented',
            'cannot_trim',
          ])
            reason: Errors.trim(VideoRefusal(reason)),
        };
        expect(byReason.values.toSet(), hasLength(byReason.length));
        expect(byReason['damaged'], contains('damaged'));
        expect(byReason['unsupported_format'], contains('format'));
        expect(byReason['fragmented'], contains('trim'));
        expect(Errors.trim(const VideoRefusal(null)), Errors.cantTrimVideo);
        expect(
          Errors.transcode(const VideoRefusal('something_new')),
          Errors.unreadableVideo,
        );
        expect(
          Errors.retryJob(const VideoRefusal(null)),
          'The file this job used is missing or can no longer be read.',
        );
      },
    );
  });

  test('Errors.followRefused avoids calendar jargon (#4885)', () {
    for (final reason in FollowRefusal.values) {
      final text = Errors.followRefused(reason);
      expect(text, endsWith('.'));
      for (final word in const ['iCal', 'ICS', 'feed', 'subscribe']) {
        expect(text.toLowerCase(), isNot(contains(word.toLowerCase())));
      }
    }
    expect(
      Errors.message(
        const FollowCalendarRefused(400, FollowRefusal.notACalendar),
        'follow the calendar',
      ),
      "That link isn't a calendar. Check you copied the whole link.",
    );
    expect(
      Errors.followRefused(FollowRefusal.homeNetwork),
      contains('inside your home network'),
    );
  });

  test('server identity copy avoids jargon and says Quark ID (#4873)', () {
    const expectedId = 'ABCD-EFGH-IJKL-MNOP';
    const presentedId = 'QRST-UVWX-YZ23-4567';
    final identityMessages = [
      Errors.quarkIdMismatch(expectedId: expectedId, presentedId: presentedId),
      Errors.quarkIdChanged(expectedId: expectedId, presentedId: presentedId),
      Errors.quarkIdChanged(expectedId: expectedId),
      Errors.quarkIdUnconfirmed(presentedId: presentedId),
      Errors.quarkIdUnconfirmed(),
      Errors.quarkIdVerificationFailed,
      Errors.pairingQuarkIdMismatch(
        expectedId: expectedId,
        presentedId: presentedId,
      ),
      Errors.pairingQuarkIdFailed,
      Errors.pairingLinkInvalid,
      Errors.pairingAlreadyPinned(
        expectedId: expectedId,
        presentedId: presentedId,
      ),
      Errors.signInRedirected,
      Errors.forgetQuarkIdPrompt,
      Errors.reviewQuarkIdPrompt,
      Errors.reviewQuarkIdUnchanged,
      Errors.changeAddressPrompt,
      Errors.changeAddressFromMenuHint,
      Errors.changeAddressUnpinnedPrompt,
      Errors.enterQuarkAddress,
    ];
    for (final copy in identityMessages) {
      final lower = copy.toLowerCase();
      for (final forbidden in const ['key', 'fingerprint', 'signature']) {
        expect(
          lower,
          isNot(contains(forbidden)),
          reason: '"$copy" must not contain "$forbidden"',
        );
      }
    }
    expect(
      Errors.message(
        const ServerIdentityMismatchException(
          expectedId: expectedId,
          presentedId: presentedId,
        ),
        'sign in',
      ),
      allOf(contains(expectedId), contains(presentedId), contains('Quark ID')),
    );
    expect(
      Errors.message(
        const ServerIdentityUnconfirmedException(presentedId: presentedId),
        'sign in',
      ),
      allOf(contains(presentedId), contains('Quark ID')),
    );
    expect(
      Errors.message(const ServerIdentityVerificationException(), 'sign in'),
      Errors.quarkIdVerificationFailed,
    );
    expect(
      Errors.message(const SignInRedirectException(302), 'sign in'),
      Errors.signInRedirected,
    );
  });

  test('throwApiError prefers Quark message and falls back to status', () {
    expect(
      () => throwApiError(503, 'server busy, please retry', 'Mount failed'),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          'server busy, please retry',
        ),
      ),
    );
    expect(
      () => throwApiError(500, null, 'Mount failed'),
      throwsA(
        isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
      ),
    );
  });

  test('Errors.updatesUnavailable uses plain language for each code', () {
    for (final (code, matcher) in [
      ('unsupported_os', contains('Quark home device')),
      ('not_service', contains('not set up')),
      ('ota_not_configured', contains('not set up')),
      (null, equals("Automatic updates aren't available on this device.")),
    ]) {
      expect(Errors.updatesUnavailable(code), matcher, reason: '$code');
    }
  });

  test(
    'vault integrity copy uses plain words with zero crypto jargon (#3617, #3703)',
    () {
      final copy = [
        Errors.vaultIntegrityRollbackHeadline,
        Errors.vaultIntegrityRollbackDetail(formattedDate: '2026-12-15'),
        Errors.vaultIntegrityRollbackDetail(manifestStripped: true),
        Errors.vaultIntegrityRollbackDetail(),
        Errors.vaultIntegrityTamperedHeadline,
        Errors.vaultIntegrityTamperedDetail(missingCount: 2, changedCount: 1),
        Errors.vaultIntegrityTamperedDetail(
          missingCount: 0,
          changedCount: 0,
          badManifest: true,
        ),
        Errors.vaultIntegrityForkHeadline,
        Errors.vaultIntegrityForkDetail,
        Errors.vaultIntegrityReplacedHeadline,
        Errors.vaultIntegrityReplacedDetail,
        Errors.vaultIntegrityPinCorruptHeadline,
        Errors.vaultIntegrityPinCorruptDetail,
        Errors.vaultIntegrityPinStorageHeadline,
        Errors.vaultIntegrityPinStorageDetail,
        Errors.vaultIntegrityPinStorageFailed,
        Errors.vaultIntegrityTrustCurrentBody,
        Errors.vaultIntegrityKeepVersionTitle,
        Errors.vaultIntegrityKeepVersionBody,
        Errors.vaultIntegrityKeepVersionAction,
        Errors.vaultIntegrityUseVaultTitle,
        Errors.vaultIntegrityUseVaultBody,
        Errors.vaultIntegrityUseVaultAction,
        Errors.vaultWritesPaused,
        Errors.vaultUnopenableItems(1),
        Errors.vaultUnopenableItems(3),
        Errors.vaultUnopenableItemsDetail,
        Errors.vaultUpdateRequired,
      ];
      for (final line in copy) {
        final lower = line.toLowerCase();
        for (final jargon in const [
          'manifest',
          'mac',
          'blake2',
          'digest',
          'rollback',
          'counter',
        ]) {
          expect(
            RegExp(r'\b' + jargon + r'\b').hasMatch(lower),
            isFalse,
            reason: '"$line" must not contain jargon "$jargon"',
          );
        }
      }
      expect(
        Errors.vaultIntegrityRollbackDetail(formattedDate: '2026-12-15'),
        contains(
          'Your vault looks older than it was. Only continue if you restored it yourself.',
        ),
      );
      expect(
        Errors.vault(const ApiException(426), 'save the entry'),
        Errors.vaultUpdateRequired,
      );
    },
  );

  // The rule this file exists to keep: error copy comes from Errors, never
  // from a string literal at the call site (#1622). A single missed `$e` is
  // how the raw SocketException dump reached the settings page.
  test('no user-facing string interpolates a thrown object', () {
    final offenders = <String>[];
    final userFacing = RegExp(
      r"""(Text|_showMessage|SnackBar)\(\s*'[^']*\$\{?(e|err|error)\b""",
    );

    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('debugPrint')) continue;
        if (userFacing.hasMatch(lines[i])) {
          offenders.add('${entity.path}:${i + 1}: ${lines[i].trim()}');
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason:
          'Use Errors.message(error, "do the thing") instead of putting a '
          'thrown object into text a user reads.',
    );
  });

  test(
    'a voice room out of reach fits home or away without naming a vendor (#5984)',
    () {
      const homeAdvice =
          "Can't reach voice on this Quark. Try again in a moment. If it "
          'keeps happening, ask an admin to check that the network lets the '
          "Quark's voice port through.";

      for (final isBrowser in [false, true]) {
        for (final atHome in [false, true]) {
          final copy = Errors.voiceRoomUnreachable(
            isBrowser: isBrowser,
            atHome: atHome,
          );
          final lower = copy.toLowerCase();
          for (final forbidden in const [
            'tailscale',
            'headscale',
            'wireguard',
            'tailnet',
            'tsnet',
          ]) {
            expect(
              lower,
              isNot(contains(forbidden)),
              reason: '"$copy" must not name "$forbidden"',
            );
          }
        }
      }

      // Apps (home or away) and browsers at home get the at-home advice,
      // without away-from-home copy.
      expect(
        Errors.voiceRoomUnreachable(isBrowser: false, atHome: true),
        homeAdvice,
      );
      expect(
        Errors.voiceRoomUnreachable(isBrowser: false, atHome: false),
        homeAdvice,
      );
      expect(
        Errors.voiceRoomUnreachable(isBrowser: true, atHome: true),
        homeAdvice,
      );
      expect(homeAdvice.toLowerCase(), isNot(contains('away from home')));
      expect(homeAdvice, isNot(contains('Quark app')));

      // Only a browser away from home gets away-from-home advice pointing to
      // the Quark app.
      final browserAway = Errors.voiceRoomUnreachable(
        isBrowser: true,
        atHome: false,
      );
      expect(
        browserAway,
        allOf(
          startsWith("Can't reach voice on this Quark."),
          contains('away from home'),
          contains('Quark app'),
        ),
      );

      for (final localHost in const [
        'quark.local',
        'quark.home.local',
        'butler.lan',
        'butler.home.arpa',
        'quark',
        'localhost',
        'quark.localhost',
        '192.168.1.20',
        '10.0.0.5',
        '172.16.0.1',
        '127.0.0.1',
        '::1',
        'fe80::1',
        'fd00::1',
      ]) {
        expect(
          Errors.voiceRoomJoin(
            const ChatRoomUnreachable(),
            isBrowser: true,
            host: localHost,
          ),
          homeAdvice,
          reason: 'local host $localHost should get at-home advice',
        );
      }

      for (final remoteHost in const [
        '100.64.0.7',
        '100.127.255.254',
        'fd7a:115c:a1e0::7',
        'FD7A:115C:A1E0:0000::1',
        'quark-1234.tailnet.ts.net',
        'home.mydomain.com',
        'quark.example.com',
        '203.0.113.10',
      ]) {
        expect(
          Errors.voiceRoomJoin(
            const ChatRoomUnreachable(),
            isBrowser: true,
            host: remoteHost,
          ),
          browserAway,
          reason: 'non-local host $remoteHost should get away-from-home advice',
        );
        expect(
          Errors.voiceRoomLost(
            const ChatRoomUnreachable(),
            isBrowser: true,
            host: remoteHost,
          ),
          'The voice room was disconnected. $browserAway',
          reason: 'lost room on $remoteHost should carry away-from-home advice',
        );
      }
    },
  );

  test('vault password errors specify Quark password (#6080)', () {
    for (final line in [
      Errors.vaultWrongPassword,
      Errors.vaultNotLoginPassword,
      Errors.vaultWrongBackupPassword,
      Errors.vaultRewrapWrongPassword,
      Errors.vaultBiometricChanged,
      Errors.vaultBiometricStale,
      Errors.vaultBiometricFailed,
      Errors.vaultBiometricUnavailable,
    ]) {
      expect(
        line,
        contains('Quark password'),
        reason: '"$line" should name Quark password',
      );
    }
  });
}
