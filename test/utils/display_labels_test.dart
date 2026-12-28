import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/backup_run_label.dart';
import 'package:quark/utils/host_display.dart';
import 'package:quark/utils/list_date_label.dart';
import 'package:quark/utils/vault_import_summary.dart';
import 'package:quark/utils/voice_memo_name.dart';

void main() {
  // A backup run is named by its folder, in the Quark's local time (#4032).
  group('backupRunLabel', () {
    test('a run folder reads as its day and minute', () {
      expect(backupRunLabel('2026-11-02 09.00'), 'Nov 2, 09.00');
      expect(backupRunLabel('2026-01-15 21.57 (2)'), 'Jan 15, 21.57 (2)');
    });

    test('any other folder is shown as it is', () {
      expect(backupRunLabel('old layout'), 'old layout');
      expect(backupRunLabel('2026-13-02 09.00'), '2026-13-02 09.00');
    });

    test('a run item names its size and its drives', () {
      final item = backupRunItem(
        const BackupRun(
          folder: '2026-11-02 09.00',
          sizeBytes: 1536,
          drives: [
            (folder: 'Built-in storage', serial: '', name: ''),
            (folder: 'Photos (USB 90C82C65)', serial: '90C8', name: 'Photos'),
          ],
        ),
      );

      expect(item.id, '2026-11-02 09.00');
      expect(item.time, 'Nov 2, 09.00');
      expect(item.size, '1.5 KB');
      expect(item.drives, 'Built-in storage, Photos');
    });
  });

  // #2033: the drawer header names the Quark on screen, and the address under
  // the nickname has a drawer's width to say which device that is.
  group('shortHostAddress', () {
    test('drops the scheme, which is the same on every entry', () {
      expect(shortHostAddress('https://quark.home.local'), 'quark.home.local');
      expect(shortHostAddress('http://quark.home.local'), 'quark.home.local');
    });

    test('keeps a port, which is what tells two local Quarks apart', () {
      expect(shortHostAddress('http://localhost:8080'), 'localhost:8080');
      expect(
        shortHostAddress('https://192.168.1.40:8443'),
        '192.168.1.40:8443',
      );
    });

    test('drops a trailing slash', () {
      expect(shortHostAddress('https://quark.home.local/'), 'quark.home.local');
    });

    test('leaves something that is not a URL alone', () {
      // The web build stores the origin-relative '/', which has no host to show.
      expect(shortHostAddress('/'), '');
      expect(shortHostAddress('quark.home.local'), 'quark.home.local');
    });

    test('an unset host is an empty label, not "null"', () {
      expect(shortHostAddress(null), '');
      expect(shortHostAddress('   '), '');
    });
  });

  // #4227: the date a Docs, Sheets or Slides row shows beside its folder.
  group('listDateLabel', () {
    final now = DateTime(2026, 11, 16, 9, 30);

    test('today and yesterday by calendar day', () {
      expect(listDateLabel(DateTime(2026, 11, 16, 0, 5), now: now), 'Today');
      expect(
        listDateLabel(DateTime(2026, 11, 15, 23, 50), now: now),
        'Yesterday',
      );
      expect(
        listDateLabel(DateTime(2026, 11, 15, 0, 1), now: now),
        'Yesterday',
      );
    });

    test('a yesterday across a month boundary', () {
      expect(
        listDateLabel(
          DateTime(2026, 10, 31, 12),
          now: DateTime(2026, 11, 1, 8),
        ),
        'Yesterday',
      );
    });

    test('older days this year read as month and day', () {
      expect(listDateLabel(DateTime(2026, 11, 11), now: now), 'Nov 11');
      expect(listDateLabel(DateTime(2026, 1, 2), now: now), 'Jan 2');
    });

    test('another year names it', () {
      expect(listDateLabel(DateTime(2024, 11, 11), now: now), 'Nov 11, 2024');
    });
  });

  // #2543: a Proton Pass export carries notes, aliases and cards the vault has
  // no place for. They are counted apart from duplicates and errors, so the
  // summary doesn't call them either.
  group('vaultImportSummary', () {
    test('reports only what was imported when nothing else happened', () {
      expect(
        vaultImportSummary((imported: 12, skipped: 0, ignored: 0, errors: [])),
        'Imported 12 entries',
      );
    });

    test('names each count that happened', () {
      expect(
        vaultImportSummary((
          imported: 2,
          skipped: 1,
          ignored: 3,
          errors: ['Row 7: login has no username or password'],
        )),
        'Imported 2 entries, 1 skipped (duplicates), 3 non-login items left out, 1 errors',
      );
    });
  });

  // #4930: a voice memo is named with the date and time it was recorded.
  test('voiceMessagesName has one date for one day (#5839)', () {
    final first = DateTime(2026, 12, 12, 9);
    expect(
      voiceMessagesName(first, DateTime(2026, 12, 14)),
      'Voice messages 2026-12-12 to 2026-12-14.m4a',
    );
    expect(
      voiceMessagesName(first, DateTime(2026, 12, 12, 23)),
      'Voice messages 2026-12-12.m4a',
    );
  });

  group('voiceMemoName', () {
    test('names the memo with the date and time, padded', () {
      expect(
        voiceMemoName(DateTime(2026, 1, 2, 3, 4, 5), 'm4a'),
        'Voice memo 2026-01-02 03-04-05.m4a',
      );
    });

    test('keeps the extension it is given and no colons', () {
      final name = voiceMemoName(DateTime(2026, 12, 16, 23, 59, 59), 'wav');

      expect(name, 'Voice memo 2026-12-16 23-59-59.wav');
      expect(name, isNot(contains(':')));
    });
  });
}
