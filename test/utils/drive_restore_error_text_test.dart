import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/error_text.dart';

/// The sentences a person reads when a restore from a backup drive is turned
/// away (#5393): plain words, what to do next, and never a code.
void main() {
  String text(DriveRestoreRefusedException error) =>
      Errors.driveRestore(error, 'check the backup');

  test('a wrong key says to check the words and that nothing changed', () {
    final sentence = text(
      const DriveRestoreRefusedException('wrong_backup_key'),
    );
    expect(sentence, contains('do not open this drive'));
    expect(sentence, contains('Nothing on the drive was changed'));
  });

  test('a backup from a newer Quark names the version when it is known', () {
    expect(
      text(
        const DriveRestoreRefusedException(
          'backup_from_newer_version',
          requiredQuarkVersion: '2.4.0',
        ),
      ),
      contains('Quark 2.4.0'),
    );
    expect(
      text(const DriveRestoreRefusedException('backup_from_newer_version')),
      contains('Update this Quark'),
    );
  });

  test('a damaged backup mentions the earlier ones only when there are '
      'some', () {
    expect(
      text(
        const DriveRestoreRefusedException(
          'backup_unreadable',
          earlierRuns: ['2026-11-01 09.00'],
        ),
      ),
      contains('An earlier backup on this drive may still work'),
    );
    expect(
      text(const DriveRestoreRefusedException('backup_unreadable')),
      isNot(contains('earlier backup')),
    );
  });

  test('too little room gives both sizes', () {
    final sentence = text(
      const DriveRestoreRefusedException(
        'not_enough_space',
        neededBytes: 2 * 1024 * 1024 * 1024,
        freeBytes: 1024 * 1024 * 1024,
      ),
    );
    expect(sentence, contains('2.0 GB'));
    expect(sentence, contains('1.0 GB'));
  });

  test('a code this app does not know uses the Quark\'s own sentence', () {
    expect(
      text(
        const DriveRestoreRefusedException(
          'no_complete_backup',
          serverMessage: 'This drive has no finished backup on it.',
        ),
      ),
      'This drive has no finished backup on it.',
    );
    expect(
      text(const DriveRestoreRefusedException('something_new')),
      "Couldn't check the backup.",
    );
  });

  test('no sentence shows a code', () {
    for (final code in [
      'invalid_backup_key',
      'wrong_backup_key',
      'drive_not_found',
      'already_set_up',
      'backup_from_newer_version',
      'not_enough_space',
      'backup_unreadable',
    ]) {
      expect(text(DriveRestoreRefusedException(code)), isNot(contains('_')));
    }
  });

  test('anything else is the ordinary message', () {
    expect(
      Errors.driveRestore(const ApiException(500), 'check the backup'),
      Errors.message(const ApiException(500), 'check the backup'),
    );
  });
}
