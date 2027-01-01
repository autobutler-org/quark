import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/recovery_phrase_file.dart';

void main() {
  const phrase =
      'apple-banana-cedar-delta-ember-forest-garden-harbor-'
      'island-jasmine-kettle-lemon-meadow-nectar-olive-pebble';

  group('recoveryPhraseFileName', () {
    test('uses the username when present', () {
      expect(
        recoveryPhraseFileName(username: 'alice'),
        'quark-recovery-phrase-alice.txt',
      );
      expect(
        recoveryPhraseFileName(username: 'alice.smith_1'),
        'quark-recovery-phrase-alice.smith_1.txt',
      );
    });

    test('falls back cleanly when username is missing or unsafe', () {
      expect(recoveryPhraseFileName(), 'quark-recovery-phrase.txt');
      expect(recoveryPhraseFileName(username: ''), 'quark-recovery-phrase.txt');
      expect(
        recoveryPhraseFileName(username: '   '),
        'quark-recovery-phrase.txt',
      );
      expect(
        recoveryPhraseFileName(username: '../alice/home'),
        'quark-recovery-phrase-alice-home.txt',
      );
      expect(
        recoveryPhraseFileName(username: '///...'),
        'quark-recovery-phrase.txt',
      );
    });
  });

  group('formatRecoveryPhraseFile', () {
    test('includes username, purpose, warning, date, and exact words', () {
      final text = formatRecoveryPhraseFile(
        phrase: phrase,
        username: 'alice',
        savedAt: DateTime(2027, 1, 5),
      );

      expect(text, contains('Quark recovery phrase'));
      expect(text, contains('Account: alice'));
      expect(text, contains('Saved: 2027-01-05'));
      expect(text, contains('recovery phrase for alice'));
      expect(text, contains('reset a forgotten password'));
      expect(
        text,
        contains(
          'Anyone who has it should be treated as able to get into the account',
        ),
      );
      expect(text, contains('\n$phrase\n'));
      expect(text, isNot(contains('hunter2')));
    });

    test('reads cleanly without a username', () {
      final text = formatRecoveryPhraseFile(
        phrase: phrase,
        username: '   ',
        savedAt: DateTime(2027, 1, 5),
      );

      expect(text, isNot(contains('Account:')));
      expect(text, contains('Saved: 2027-01-05'));
      expect(text, contains('your Quark recovery phrase'));
      expect(text, contains('\n$phrase\n'));
    });
  });

  group('saveRecoveryPhraseFile', () {
    test('returns saved on native when the picker confirms a path', () async {
      late String capturedName;
      late String capturedBody;

      final outcome = await saveRecoveryPhraseFile(
        phrase: phrase,
        username: 'alice',
        savedAt: DateTime(2027, 1, 5),
        isWeb: false,
        saveBytes: (Uint8List bytes, String fileName) async {
          capturedName = fileName;
          capturedBody = utf8.decode(bytes);
          return '/tmp/$fileName';
        },
      );

      expect(outcome, RecoveryPhraseSaveOutcome.saved);
      expect(capturedName, 'quark-recovery-phrase-alice.txt');
      expect(capturedBody, contains('Account: alice'));
      expect(capturedBody, contains('Saved: 2027-01-05'));
      expect(capturedBody, contains(phrase));
    });

    test('returns canceled when the native dialog returns null', () async {
      final outcome = await saveRecoveryPhraseFile(
        phrase: phrase,
        username: 'alice',
        isWeb: false,
        saveBytes: (_, _) async => null,
      );

      expect(outcome, RecoveryPhraseSaveOutcome.canceled);
    });

    test(
      'returns downloadStarted on web so callers do not claim saved',
      () async {
        final outcome = await saveRecoveryPhraseFile(
          phrase: phrase,
          username: 'alice',
          isWeb: true,
          saveBytes: (_, fileName) async => fileName,
        );

        expect(outcome, RecoveryPhraseSaveOutcome.downloadStarted);
      },
    );

    test(
      'rethrows save failures and Errors.message never leaks the phrase',
      () async {
        const failure = FileSystemException('disk full');

        await expectLater(
          saveRecoveryPhraseFile(
            phrase: phrase,
            username: 'alice',
            isWeb: false,
            saveBytes: (_, _) async => throw failure,
          ),
          throwsA(same(failure)),
        );

        final message = recoveryPhraseSaveError(failure);
        expect(message, Errors.message(failure, 'save the recovery phrase'));
        expect(message, isNot(contains(phrase)));
        expect(message, isNot(contains('apple')));
      },
    );
  });
}
