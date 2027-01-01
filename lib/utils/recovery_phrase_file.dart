import 'dart:convert';

import 'package:flutter/foundation.dart' show Uint8List, kIsWeb;
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';

/// Saves raw [bytes] under [fileName] and returns where they landed, or null
/// when a native save dialog was canceled.
typedef RecoveryPhraseByteSaver =
    Future<String?> Function(Uint8List bytes, String fileName);

/// Result of attempting to save a recovery phrase to a file.
enum RecoveryPhraseSaveOutcome {
  /// The platform confirmed the file was written where the user chose.
  saved,

  /// The browser started downloading the file, so the app cannot know whether
  /// the user kept or canceled it.
  downloadStarted,

  /// The user closed the save dialog without saving.
  canceled,
}

/// Confirmation shown only when the app knows the file was written to disk.
const String recoveryPhraseSavedMessage = 'Recovery phrase saved.';

/// Plain-language failure copy for saving a recovery phrase. Never includes
/// the phrase itself.
String recoveryPhraseSaveError(Object error) =>
    Errors.message(error, 'save the recovery phrase');

final RegExp _unsafeFileNameChars = RegExp(r'[^a-zA-Z0-9._-]+');
final RegExp _repeatedDashes = RegExp(r'-{2,}');
final RegExp _edgePunctuation = RegExp(r'^[.-]+|[.-]+$');

/// Default plain-text file name for saving an account's recovery phrase.
///
/// Produces `quark-recovery-phrase-<username>.txt`, or
/// `quark-recovery-phrase.txt` when [username] is empty or has no safe
/// filename characters.
String recoveryPhraseFileName({String? username}) {
  final raw = username?.trim() ?? '';
  if (raw.isEmpty) return 'quark-recovery-phrase.txt';
  final safe = raw
      .replaceAll(_unsafeFileNameChars, '-')
      .replaceAll(_repeatedDashes, '-')
      .replaceAll(_edgePunctuation, '');
  if (safe.isEmpty) return 'quark-recovery-phrase.txt';
  return 'quark-recovery-phrase-$safe.txt';
}

String _formatDate(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

/// Formats the plain-text file holding [phrase] for [username].
///
/// Built locally on the device. Holds the words exactly as shown, in the same
/// order, with the account name, saved date, purpose, and warning that anyone
/// with this file should be treated as able to get into the account. Holds no
/// password or other secret.
String formatRecoveryPhraseFile({
  required String phrase,
  String? username,
  DateTime? savedAt,
}) {
  final trimmedUsername = username?.trim() ?? '';
  final date = _formatDate(savedAt ?? DateTime.now());
  final buffer = StringBuffer()
    ..writeln('Quark recovery phrase')
    ..writeln();
  if (trimmedUsername.isNotEmpty) {
    buffer.writeln('Account: $trimmedUsername');
  }
  buffer
    ..writeln('Saved: $date')
    ..writeln()
    ..writeln(
      trimmedUsername.isNotEmpty
          ? 'This file holds the Quark recovery phrase for $trimmedUsername.'
          : 'This file holds your Quark recovery phrase.',
    )
    ..writeln('Use it to reset a forgotten password.')
    ..writeln()
    ..writeln('Recovery phrase:')
    ..writeln(phrase)
    ..writeln()
    ..writeln('Important:')
    ..writeln(
      'This file is plain, unprotected text. Anyone who has it should be '
      'treated as able to get into the account. Keep it somewhere safe and '
      'delete any copies you do not need.',
    );
  return buffer.toString();
}

/// Creates the plain-text recovery phrase file on this device and saves it
/// through the platform save dialog (native) or browser download (web).
///
/// On native platforms returns [RecoveryPhraseSaveOutcome.saved] when the
/// dialog confirms a destination, or [RecoveryPhraseSaveOutcome.canceled] when
/// closed without saving. On web returns
/// [RecoveryPhraseSaveOutcome.downloadStarted] because the browser does not
/// report whether a download was kept or canceled.
Future<RecoveryPhraseSaveOutcome> saveRecoveryPhraseFile({
  required String phrase,
  String? username,
  DateTime? savedAt,
  bool isWeb = kIsWeb,
  RecoveryPhraseByteSaver? saveBytes,
}) async {
  final fileName = recoveryPhraseFileName(username: username);
  final contents = formatRecoveryPhraseFile(
    phrase: phrase,
    username: username,
    savedAt: savedAt,
  );
  final bytes = Uint8List.fromList(utf8.encode(contents));
  final saved = await (saveBytes ?? FilesService.saveBytesToFile)(
    bytes,
    fileName,
  );
  if (saved == null) return RecoveryPhraseSaveOutcome.canceled;
  if (isWeb) return RecoveryPhraseSaveOutcome.downloadStarted;
  return RecoveryPhraseSaveOutcome.saved;
}
