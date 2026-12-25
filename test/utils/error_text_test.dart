// cspell:ignore EFGH IJKL MNOP QRST UVWX
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  group('Errors.message', () {
    test('never returns the thrown object text', () {
      final leaky = Exception(
        'ClientException with SocketException: Connection refused (OS Error: '
        'Connection refused, errno = 61), address = quark.local, port = 51457',
      );
      final message = Errors.message(leaky, 'load remote access status');
      expect(message, "Couldn't load remote access status.");
      expect(message, isNot(contains('SocketException')));
      expect(message, isNot(contains('errno')));
    });

    test('an unreachable Quark gets the disconnected copy, not a failure', () {
      expect(
        Errors.message(http.ClientException('Connection refused'), 'load'),
        quarkDisconnectedInline,
      );
      expect(
        Errors.message(TimeoutException('no answer'), 'load'),
        quarkDisconnectedInline,
      );
    });

    test('maps the statuses the Quark actually returns', () {
      expect(
        Errors.message(const ApiException(403), 'delete the album'),
        "You don't have permission to delete the album.",
      );
      expect(
        Errors.message(const ApiException(404), 'open the file'),
        contains('no longer there'),
      );
      expect(
        Errors.message(const ApiException(500), 'save the document'),
        'Your Quark ran into a problem. Try again.',
      );
      expect(
        Errors.message(const ApiException(401), 'save the document'),
        Errors.sessionExpired,
      );
      // Chat writes are rate limited per account (#2485).
      expect(
        Errors.message(const ApiException(429), 'send the message'),
        'Too many requests. Wait a moment and try again.',
      );
    });

    test('a 401 from the shared client says the session is gone', () {
      expect(
        Errors.message(const UnauthorizedException(), 'load your files'),
        Errors.sessionExpired,
      );
    });

    test('falls back to the action for a status with no special copy', () {
      expect(
        Errors.message(const ApiException(418), 'brew the coffee'),
        "Couldn't brew the coffee.",
      );
    });

    test('passes the Quark\'s own copy through as a sentence', () {
      expect(
        Errors.message(
          const MessageException('server busy, please retry'),
          'load your photos',
        ),
        'Server busy, please retry.',
      );
      expect(
        Errors.message(const MessageException('Invalid credentials.'), 'x'),
        'Invalid credentials.',
      );
    });

    test('a failure recorded without an error still gets a sentence', () {
      expect(
        Errors.message(null, 'upload cat.jpg'),
        "Couldn't upload cat.jpg.",
      );
    });

    test('chatPin maps 409 to the 25-pin cap sentence and delegates others', () {
      expect(
        Errors.chatPin(const ApiException(409), 'pin the message'),
        Errors.chatPinLimitReached,
      );
      expect(
        Errors.chatPin(
          const MessageException(
            'This channel already has 25 pinned messages. Unpin one to add another.',
          ),
          'pin the message',
        ),
        Errors.chatPinLimitReached,
      );
      expect(
        Errors.chatPin(const ApiException(403), 'pin the message'),
        "You don't have permission to pin the message.",
      );
    });
  });

  group('Errors.backupRun', () {
    test('a 404 is a drive with no backups yet', () {
      expect(
        Errors.backupRun(const ApiException(404), 'restore the files'),
        Errors.noBackupsYet,
      );
    });

    test('a 409 is a drive a backup or restore is using', () {
      expect(
        Errors.backupRun(const ApiException(409), 'delete the backup'),
        Errors.backupDriveBusy,
      );
    });

    test('anything else reads like Errors.message', () {
      expect(
        Errors.backupRun(const MessageException('no such run'), 'x'),
        'No such run.',
      );
    });
  });

  group('Errors.backupFailed', () {
    test('a backup that did not fit reads as a sentence', () {
      expect(
        Errors.backupFailed(
          'not enough space on Backup A for this backup: delete old backups '
          'or use a bigger drive',
        ),
        'Not enough space on Backup A for this backup: delete old backups or '
        'use a bigger drive.',
      );
    });

    test('any other failure keeps its diagnostic out of the copy', () {
      const fallback = "The backup didn't finish. Try again.";
      expect(Errors.backupFailed('copy a.txt: input/output error'), fallback);
      expect(Errors.backupFailed(null), fallback);
    });
  });

  group('Errors.restore', () {
    test('a 409 says the original location is taken', () {
      expect(
        Errors.restore(const ApiException(409), 'restore the item'),
        Errors.restoreConflict,
      );
    });

    test('anything else reads like Errors.message', () {
      expect(
        Errors.restore(const ApiException(404), 'restore the item'),
        Errors.message(const ApiException(404), 'restore the item'),
      );
      expect(
        Errors.restore(Exception('boom'), 'restore the item'),
        "Couldn't restore the item.",
      );
    });
  });

  group('Errors.selection (#4154)', () {
    String download(String photos) => 'download $photos';

    test('names how many of the selection failed', () {
      expect(
        Errors.selection(
          const ApiException(500),
          download,
          failed: 3,
          total: 50,
        ),
        "Couldn't download 3 of 50 photos. Your Quark ran into a problem. "
        'Try again.',
      );
    });

    test('a reason that already names the action is not repeated', () {
      expect(
        Errors.selection(
          const ApiException(403),
          download,
          failed: 2,
          total: 2,
        ),
        "You don't have permission to download the 2 photos.",
      );
    });

    test('one photo reads "the photo"', () {
      expect(
        Errors.selection(Exception('x'), download, failed: 1, total: 1),
        "Couldn't download the photo.",
      );
    });
  });

  group('Errors.album', () {
    test('a 409 says a sibling already has the name', () {
      expect(
        Errors.album(const ApiException(409), 'rename the album'),
        "There's already an album with that name here.",
      );
    });

    test('the slash refusal reads as its own sentence', () {
      expect(
        Errors.album(
          const MessageException(Errors.albumNameHasSlash),
          'create the album',
        ),
        "Album names can't contain a slash.",
      );
    });

    test('anything else reads like Errors.message', () {
      expect(
        Errors.album(const ApiException(403), 'rename the album'),
        Errors.message(const ApiException(403), 'rename the album'),
      );
    });
  });

  group('Errors.autoAdd', () {
    test('a 400 names both dates and tags', () {
      final message = Errors.autoAdd(const ApiException(400), 'save the rule');
      expect(message, Errors.autoAddRuleInvalid);
      expect(message, contains('dates'));
      expect(message, contains('tags'));
    });

    test('anything else delegates to Errors.album', () {
      expect(
        Errors.autoAdd(const ApiException(409), 'save the rule'),
        Errors.album(const ApiException(409), 'save the rule'),
      );
      expect(
        Errors.autoAdd(const ApiException(500), 'save the rule'),
        Errors.album(const ApiException(500), 'save the rule'),
      );
    });
  });

  group('Errors.photoTag', () {
    test('a 409 says the account already has a tag with that name', () {
      expect(
        Errors.photoTag(const ApiException(409), 'rename the tag'),
        'You already have a tag with that name.',
      );
    });

    test("the Quark's own text reads as a sentence", () {
      expect(
        Errors.photoTag(
          const MessageException('you can have at most 1,000 tags'),
          'tag the photos',
        ),
        'You can have at most 1,000 tags.',
      );
    });

    test('anything else reads like Errors.message', () {
      for (final action in [
        'tag the photos',
        'rename the tag',
        'remove the tag',
        'load your tags',
      ]) {
        expect(
          Errors.photoTag(const ApiException(500), action),
          Errors.message(const ApiException(500), action),
        );
      }
    });
  });

  group('Errors.transcode', () {
    test('a 422 says the video cannot be read', () {
      expect(Errors.transcode(const ApiException(422)), Errors.unreadableVideo);
    });

    test('a 500 says the conversion was not queued', () {
      expect(
        Errors.transcode(const ApiException(500)),
        Errors.transcodeNotQueued,
      );
      expect(
        Errors.transcodeNotQueued,
        isNot(Errors.message(const ApiException(500), 'convert the video')),
      );
    });

    test('anything else but a 403 reads like Errors.message', () {
      for (final status in [404, 501]) {
        expect(
          Errors.transcode(ApiException(status)),
          Errors.message(ApiException(status), 'convert the video'),
        );
      }
    });
  });

  group('video the browser cannot show', () {
    test('a container refusal names the container and not the codec', () {
      final message = Errors.unsupportedVideoContainer('.TS');
      expect(message, contains('.TS'));
      expect(message, contains('Download'));
      expect(message.toLowerCase(), isNot(contains('codec')));
    });

    test('a codec refusal names the codec and offers a download', () {
      expect(Errors.unsupportedVideoCodec.toLowerCase(), contains('codec'));
      expect(Errors.unsupportedVideoCodec, contains('Download'));
    });
  });

  group('Errors.trim', () {
    test('a 422 says the video cannot be trimmed', () {
      expect(Errors.trim(const ApiException(422)), Errors.cantTrimVideo);
    });

    test('anything else reads like Errors.message', () {
      for (final status in [404, 500]) {
        expect(
          Errors.trim(ApiException(status)),
          Errors.message(ApiException(status), 'trim the video'),
        );
      }
    });
  });

  group('a video refusal names its cause (#3423)', () {
    test('the 422 body is read into a reason', () {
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
    });

    test('a file that is there is never called gone', () {
      for (final reason in ['unsupported_format', 'damaged']) {
        for (final message in [
          Errors.transcode(VideoRefusal(reason)),
          Errors.trim(VideoRefusal(reason)),
        ]) {
          expect(message, isNot(contains('no longer')));
          expect(message, isNot(contains('moved or deleted')));
        }
      }
    });

    test('each reason has its own sentence, the same for every action', () {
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
      expect(
        Errors.transcode(const VideoRefusal('damaged')),
        byReason['damaged'],
      );
      expect(
        Errors.transcode(const VideoRefusal('unsupported_format')),
        byReason['unsupported_format'],
      );
    });

    test('a trim the Quark cannot cut says why', () {
      expect(
        Errors.trim(const VideoRefusal('fragmented')),
        isNot(Errors.trim(const VideoRefusal('cannot_trim'))),
      );
      expect(Errors.trim(const VideoRefusal('fragmented')), contains('trim'));
    });

    test('a 422 with no reason keeps the general sentence', () {
      expect(Errors.trim(const VideoRefusal(null)), Errors.cantTrimVideo);
      expect(
        Errors.transcode(const VideoRefusal('something_new')),
        Errors.unreadableVideo,
      );
    });

    test('a file the browser will not play does not blame the codec', () {
      expect(Errors.unplayableMedia.toLowerCase(), isNot(contains('codec')));
    });
  });

  group('Errors.importPowerPoint', () {
    test('a 400 says the file could not be read as a PowerPoint file', () {
      expect(
        Errors.importPowerPoint(const ApiException(400)),
        Errors.unreadablePowerPoint,
      );
    });

    test('a 403 says the folder is not writable', () {
      expect(
        Errors.importPowerPoint(const ApiException(403)),
        Errors.cantSaveInFolder,
      );
    });

    test('anything else reads like Errors.message', () {
      for (final error in [const ApiException(404), Exception('boom')]) {
        expect(
          Errors.importPowerPoint(error),
          Errors.message(error, 'import the presentation'),
        );
      }
    });
  });

  group('Errors.chartData', () {
    test('a grid past the chart limits names the limits', () {
      expect(Errors.chartData(ArgumentError('too big')), Errors.chartTooLarge);
      expect(Errors.chartTooLarge, contains('50 series'));
    });

    test('anything else reads like Errors.message', () {
      expect(Errors.chartData(Exception('x')), "Couldn't update the chart.");
    });

    test('a value that is not a number and an empty paste have copy', () {
      expect(Errors.chartValueNotNumber, 'Enter a number.');
      expect(Errors.chartPasteNoTable, contains('spreadsheet'));
    });
  });

  group('jobs refused with a 403', () {
    test('a conversion says the folder is not writable', () {
      expect(
        Errors.transcode(const ApiException(403)),
        "You can't save files in that folder.",
      );
    });

    test('a retry says the folder is not writable', () {
      expect(
        Errors.retryJob(const ApiException(403)),
        "You can't save files in that folder.",
      );
    });

    test('a cancel gets the generic permission copy', () {
      expect(
        Errors.cancelJob(const ApiException(403)),
        "You don't have permission to cancel the job.",
      );
    });
  });

  group('Errors.retryJob', () {
    test('a 409 says the job cannot be retried', () {
      expect(
        Errors.retryJob(const ApiException(409)),
        "That job can't be retried.",
      );
    });

    test('a 422 does not claim a file that is there is gone (#3423)', () {
      expect(
        Errors.retryJob(const ApiException(422)),
        'The file this job used is missing or can no longer be read.',
      );
    });

    test('a 422 naming a reason says why, as a conversion does (#4255)', () {
      for (final reason in ['damaged', 'unsupported_format']) {
        expect(
          Errors.retryJob(VideoRefusal(reason)),
          Errors.transcode(VideoRefusal(reason)),
        );
      }
      expect(
        Errors.retryJob(const VideoRefusal(null)),
        'The file this job used is missing or can no longer be read.',
      );
    });

    test('a 404 says the job is gone', () {
      expect(
        Errors.retryJob(const ApiException(404)),
        'That job no longer exists.',
      );
    });

    test('anything else reads like Errors.message', () {
      expect(Errors.retryJob(Exception('boom')), "Couldn't retry the job.");
    });
  });

  group('Errors.photoEdit', () {
    test('maps 415 and 413 to photo edit copy', () {
      expect(
        Errors.photoEdit(const ApiException(415), 'save the photo'),
        Errors.photoEditUnsupportedFormat,
      );
      expect(
        Errors.photoEdit(const ApiException(413), 'save the photo'),
        Errors.photoEditTooLarge,
      );
    });

    test('anything else reads like Errors.message', () {
      expect(
        Errors.photoEdit(const ApiException(403), 'save the photo'),
        Errors.message(const ApiException(403), 'save the photo'),
      );
    });
  });

  group('Errors.followRefused (#4885)', () {
    test('every refusal is said without calendar jargon', () {
      for (final reason in FollowRefusal.values) {
        final text = Errors.followRefused(reason);
        expect(text, endsWith('.'));
        for (final word in const ['iCal', 'ICS', 'feed', 'subscribe']) {
          expect(text.toLowerCase(), isNot(contains(word.toLowerCase())));
        }
      }
    });

    test('a refused follow reaches the page through Errors.message', () {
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
  });

  group('server identity copy (#4873)', () {
    const expectedId = 'ABCD-EFGH-IJKL-MNOP';
    const presentedId = 'QRST-UVWX-YZ23-4567';

    test('never uses key, fingerprint, or signature and says Quark ID', () {
      final identityMessages = [
        Errors.quarkIdMismatch(
          expectedId: expectedId,
          presentedId: presentedId,
        ),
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
        allOf(
          contains(expectedId),
          contains(presentedId),
          contains('Quark ID'),
        ),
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
  });

  group('throwApiError', () {
    test('prefers the Quark\'s message when it sent one', () {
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
    });

    test('falls back to the status when the body carried no message', () {
      expect(
        () => throwApiError(500, null, 'Mount failed'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
    });
  });

  group('Errors.updatesUnavailable', () {
    test('uses plain language for every backend reason code', () {
      expect(
        Errors.updatesUnavailable('unsupported_os'),
        contains('Quark home device'),
      );
      expect(Errors.updatesUnavailable('not_service'), contains('not set up'));
      expect(
        Errors.updatesUnavailable('ota_not_configured'),
        contains('not set up'),
      );
      expect(
        Errors.updatesUnavailable(null),
        "Automatic updates aren't available on this device.",
      );
    });
  });

  group('vault integrity copy (#3617, #3703)', () {
    test('uses plain words with zero crypto jargon', () {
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
          'Your vault looks older than it was. Only continue if you restored '
          'it yourself.',
        ),
      );
      expect(
        Errors.vault(const ApiException(426), 'save the entry'),
        Errors.vaultUpdateRequired,
      );
    });
  });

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

  group('Errors.bluetooth (#5466)', () {
    test('409 says Bluetooth is busy or off, not that it changed', () {
      final text = Errors.bluetooth(ApiException(409, 'x'), 'pair the speaker');
      expect(text, startsWith("Couldn't pair the speaker."));
      expect(text, contains('Bluetooth is busy or off'));
    });

    test('404 says how to put the speaker back in pairing mode', () {
      expect(
        Errors.bluetooth(ApiException(404, 'x'), 'pair the speaker'),
        contains('hold its Bluetooth button'),
      );
    });

    test('other statuses fall back to Errors.message', () {
      final error = ApiException(429, 'x');
      expect(
        Errors.bluetooth(error, 'find speakers'),
        Errors.message(error, 'find speakers'),
      );
    });
  });
}
