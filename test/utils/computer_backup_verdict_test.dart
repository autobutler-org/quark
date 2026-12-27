import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/utils/backup_status_verdict.dart';
import 'package:quark/utils/computer_backup_verdict.dart';
import 'package:quark_widgets/quark_widgets.dart' show BackupStatusTone;

/// What a computer's folder backup is said to be doing (#5579).
void main() {
  final now = DateTime(2026, 12, 26, 9);
  final today = now.subtract(const Duration(hours: 2));

  ComputerBackupReport report({
    bool enabled = true,
    int backedUp = 12,
    int left = 0,
    int failed = 0,
    int deleted = 0,
    Map<String, int> skipped = const {},
    int folders = 2,
    int missing = 0,
    int unreadable = 0,
    DateTime? finished,
    bool neverFinished = false,
  }) => ComputerBackupReport(
    name: 'Den',
    backupEnabled: enabled,
    filesBackedUp: backedUp,
    filesLeft: left,
    filesFailed: failed,
    filesDeletedOnQuark: deleted,
    skipped: skipped,
    folders: folders,
    foldersMissing: missing,
    foldersUnreadable: unreadable,
    lastFinishedAt: neverFinished ? null : finished ?? today,
  );

  BackupStatusVerdict here(
    ComputerBackupReport report, {
    bool isDriveOnline = true,
    bool isCurrent = true,
  }) => computerBackupVerdict(
    report: report,
    state: computerBackupStateOf(
      report,
      now: now,
      isDriveOnline: isDriveOnline,
    ),
    now: now,
    isThisDevice: true,
    isCurrent: isCurrent,
  );

  BackupStatusVerdict elsewhere(
    ComputerBackupState state,
    ComputerBackupReport report, {
    Duration ago = const Duration(hours: 1),
  }) => computerBackupVerdict(
    report: report,
    state: state,
    now: now,
    reportedAt: now.subtract(ago),
  );

  group('this computer', () {
    test('is up to date', () {
      final verdict = here(report());
      expect(verdict.tone, BackupStatusTone.safe);
      expect(verdict.headline, 'All 12 files in these folders are safe');
      expect(verdict.facts, ['Last backed up 2 hours ago']);
    });

    test('has files left', () {
      final verdict = here(report(left: 3));
      expect(verdict.tone, BackupStatusTone.warning);
      expect(verdict.headline, '3 not yet on your Quark');
      expect(verdict.detail, '12 of 15 files are on your Quark.');
    });

    test('has not finished once', () {
      expect(
        here(report(neverFinished: true)).headline,
        "The first backup hasn't finished yet",
      );
    });

    test('has files that failed, and can retry them', () {
      final verdict = here(report(failed: 2, left: 1));
      expect(verdict.tone, BackupStatusTone.error);
      expect(verdict.headline, "2 couldn't be backed up");
      expect(verdict.canRetryAll, isTrue);
    });

    test('could not check a folder', () {
      final verdict = here(report(missing: 1, unreadable: 1, failed: 1));
      expect(verdict.headline, "2 folders couldn't be checked");
      expect(verdict.detail, contains('plug the drive in'));
      expect(verdict.detail, contains("isn't allowed to open 1 folder"));
    });

    test('has not backed up for a week', () {
      final before = now.subtract(const Duration(days: 9));
      expect(
        here(report(finished: before)).headline,
        "This computer hasn't backed up in 9 days",
      );
      expect(
        here(report(finished: now.subtract(const Duration(days: 7)))).tone,
        BackupStatusTone.safe,
      );
    });

    test('is off, has no folder, or its drive is gone', () {
      expect(here(report(enabled: false)).headline, 'Folder backup is off');
      expect(here(report(folders: 0)).headline, 'No folders are backed up');
      expect(
        here(report(), isDriveOnline: false).headline,
        'Waiting for the storage device to be plugged in',
      );
    });

    test('says only what it last knew before it has looked', () {
      final verdict = here(report(), isCurrent: false);
      expect(verdict.tone, BackupStatusTone.neutral);
      expect(verdict.headline, '12 files were safe as of 2 hours ago');
    });

    test('does not say "All" when something was left out or deleted', () {
      final verdict = here(
        report(
          deleted: 1,
          skipped: {
            ComputerBackupSkipReason.tooLarge: 2,
            ComputerBackupSkipReason.unreadable: 1,
            ComputerBackupSkipReason.toolFolders: 4,
          },
        ),
      );
      expect(verdict.tone, BackupStatusTone.info);
      expect(
        verdict.headline,
        '12 files are safe · 3 not copied · 1 deleted on your Quark',
      );
      expect(verdict.facts, [
        'Last backed up 2 hours ago',
        "1 file deleted on your Quark. It isn't copied again unless it "
            'changes.',
        '2 files too large to back up.',
        "1 file Quark couldn't open.",
        '4 folders of files that apps can make again skipped.',
      ]);
    });

    test('does not say that no files are safe', () {
      expect(
        here(report(backedUp: 0, deleted: 3)).headline,
        '3 files deleted on your Quark',
      );
    });

    test('what is never backed up does not count against it', () {
      final verdict = here(
        report(skipped: {ComputerBackupSkipReason.links: 5}),
      );
      expect(verdict.tone, BackupStatusTone.safe);
    });

    test('has nothing to back up', () {
      expect(
        here(report(backedUp: 0)).headline,
        'There are no files to back up in these folders',
      );
    });
  });

  group('another computer', () {
    test('was up to date, with the date it said so', () {
      final verdict = elsewhere(ComputerBackupState.upToDate, report());
      expect(verdict.headline, 'Den: all 12 files were safe');
      expect(verdict.facts.last, 'Last heard from 1 hour ago, on Dec 26, 2026');
    });

    test('has not checked in', () {
      final verdict = elsewhere(
        ComputerBackupState.offline,
        report(),
        ago: const Duration(days: 3),
      );
      expect(verdict.tone, BackupStatusTone.warning);
      expect(verdict.headline, "Den hasn't checked in for 3 days");
    });

    test('names the computer whatever is wrong with it', () {
      for (final state in ComputerBackupState.values) {
        final verdict = elsewhere(
          state,
          report(left: 1, failed: 1, missing: 1, deleted: 1),
        );
        expect(verdict.headline, contains('Den'), reason: state.name);
        expect(verdict.canRetryAll, isFalse);
        expect(verdict.tone, isNot(BackupStatusTone.safe));
      }
    });

    test('that never finished says so', () {
      for (final state in [
        ComputerBackupState.stalled,
        ComputerBackupState.filesLeft,
      ]) {
        expect(
          elsewhere(state, report(neverFinished: true)).headline,
          "Den hasn't finished a backup yet",
        );
      }
    });
  });
}
