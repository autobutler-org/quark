import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  /// The card names the drive, offers the restore in plain words, and says why
  /// a drive that cannot restore cannot.
  group('DriveRestoreFoundCard', () {
    testBothViewports('offers to restore from the drive', (tester, size) async {
      var restores = 0;
      await pumpAt(
        tester,
        DriveRestoreFoundCard(
          driveName: 'Backup A',
          lastBackup: 'Nov 2, 2026',
          onRestore: () => restores++,
        ),
        size: size,
      );

      expect(find.text('We found a backup drive'), findsOneWidget);
      expect(find.textContaining('last backed up Nov 2, 2026'), findsOneWidget);
      expect(find.text('Restore everything from this drive'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_found_restore')),
      );
      expect(restores, 1);
    });

    testBothViewports('a drive that cannot restore says why', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        DriveRestoreFoundCard(
          id: 'old',
          driveName: 'Old backup',
          unavailableReason:
              'Only the Quark that wrote this drive can open it.',
          onRestore: () => fail('a drive with a reason offers no restore'),
        ),
        size: size,
      );

      expect(
        find.byKey(const ValueKey('drive_restore_found_old_reason')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('drive_restore_found_old_restore')),
        findsNothing,
      );
      expect(find.textContaining('last backed up'), findsNothing);
      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);
    });
  });

  /// The confirmation says what comes back, asks about a drive that is not
  /// plugged in, and waits visibly while the restore runs.
  group('DriveRestoreConfirmation', () {
    Widget confirmation({
      List<DriveRestoreFolderItem> folders = const [
        DriveRestoreFolderItem(name: 'Built-in storage', size: '1.2 GB'),
        DriveRestoreFolderItem(name: 'Photos', size: '40 GB', attached: false),
      ],
      bool missingToBuiltIn = true,
      bool isRestoring = false,
      String? error,
      ValueChanged<bool>? onMissingToBuiltInChanged,
      VoidCallback? onRestore,
      VoidCallback? onBack,
    }) => SingleChildScrollView(
      child: DriveRestoreConfirmation(
        driveName: 'Backup A',
        backupTime: 'Nov 2, 2026',
        accounts: 3,
        admins: const ['ada'],
        folders: folders,
        totalSize: '41.2 GB',
        missingToBuiltIn: missingToBuiltIn,
        isRestoring: isRestoring,
        error: error,
        onMissingToBuiltInChanged: onMissingToBuiltInChanged ?? (_) {},
        onRestore: onRestore ?? () {},
        onBack: onBack ?? () {},
      ),
    );

    testBothViewports('says what comes back and what stays untouched', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        confirmation(error: 'This Quark does not have room.'),
        size: size,
      );

      expect(
        find.text(
          'The backup on Backup A from Nov 2, 2026 holds 3 accounts and '
          '41.2 GB of files.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('ada can manage it'), findsOneWidget);
      expect(find.text('Built-in storage'), findsOneWidget);
      expect(find.text('Photos (not plugged in)'), findsOneWidget);
      expect(find.text('This Quark does not have room.'), findsOneWidget);
      expect(
        find.text('Nothing on the backup drive is changed or removed.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);
    });

    testWidgets('restore, back and the missing-drive switch call out', (
      tester,
    ) async {
      final events = <String>[];
      await pumpAt(
        tester,
        confirmation(
          onMissingToBuiltInChanged: (value) => events.add('missing $value'),
          onRestore: () => events.add('restore'),
          onBack: () => events.add('back'),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_confirm_missing_switch')),
      );
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_confirm_restore')),
      );
      await tester.tap(
        find.byKey(const ValueKey('drive_restore_confirm_back')),
      );
      expect(events, ['missing false', 'restore', 'back']);
    });

    testWidgets('every drive plugged in asks nothing about missing drives', (
      tester,
    ) async {
      await pumpAt(
        tester,
        confirmation(
          folders: const [
            DriveRestoreFolderItem(name: 'Built-in storage', size: '1.2 GB'),
          ],
        ),
      );

      expect(
        find.byKey(const ValueKey('drive_restore_confirm_missing_switch')),
        findsNothing,
      );
    });

    testBothViewports('a running restore shows a loader and no buttons', (
      tester,
      size,
    ) async {
      await pumpAt(tester, confirmation(isRestoring: true), size: size);

      expect(
        find.byKey(const ValueKey('drive_restore_confirm_working')),
        findsOneWidget,
      );
      expect(find.textContaining('Bringing your Quark back'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('drive_restore_confirm_restore')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('drive_restore_confirm_back')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });

  /// The banner says where the copy is in plain words and offers only the
  /// action that fits.
  group('DriveRestoreStatusBanner', () {
    testBothViewports('copying shows how far along it is', (
      tester,
      size,
    ) async {
      await pumpAt(
        tester,
        DriveRestoreStatusBanner(
          phase: DriveRestoreBannerPhase.copying,
          driveName: 'Backup A',
          progress: 0.4,
          onRetry: () {},
          onDismiss: () {},
        ),
        size: size,
      );

      expect(find.text('Copying your files back'), findsOneWidget);
      expect(find.textContaining('40% so far'), findsOneWidget);
      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('drive_restore_status_progress')),
      );
      expect(bar.value, 0.4);
      expect(
        find.byKey(const ValueKey('drive_restore_status_retry')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('drive_restore_status_dismiss')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);
    });

    testBothViewports('an interrupted copy offers to carry on', (
      tester,
      size,
    ) async {
      var retries = 0;
      await pumpAt(
        tester,
        DriveRestoreStatusBanner(
          phase: DriveRestoreBannerPhase.interrupted,
          driveName: 'Backup A',
          error: "Couldn't carry on copying.",
          onRetry: () => retries++,
        ),
        size: size,
      );

      expect(find.text('Copying your files stopped'), findsOneWidget);
      expect(find.textContaining('Plug Backup A back in'), findsOneWidget);
      expect(find.text("Couldn't carry on copying."), findsOneWidget);
      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_status_retry')),
      );
      expect(retries, 1);
    });

    testBothViewports('a finished copy gives the result and can be dismissed', (
      tester,
      size,
    ) async {
      var dismissed = 0;
      await pumpAt(
        tester,
        DriveRestoreStatusBanner(
          phase: DriveRestoreBannerPhase.done,
          driveName: 'Backup A',
          filesRestored: 4212,
          leftOut: const ['Photos'],
          onDismiss: () => dismissed++,
        ),
        size: size,
      );

      expect(find.text('Your files are back'), findsOneWidget);
      expect(find.text('4212 files came back from Backup A.'), findsOneWidget);
      expect(
        find.textContaining('The files from Photos were not copied'),
        findsOneWidget,
      );
      expect(find.textContaining('Backups are paused'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('drive_restore_status_progress')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      expectNoClippedText(tester);

      await tester.tap(
        find.byKey(const ValueKey('drive_restore_status_dismiss')),
      );
      expect(dismissed, 1);
    });

    testBothViewports(
      'a finished copy with admin checklist renders all four steps and links',
      (tester, size) async {
        final toggled = <DriveRestoreChecklistStep>[];
        final opened = <DriveRestoreChecklistStep>[];
        var dismissed = 0;

        await pumpAt(
          tester,
          SingleChildScrollView(
            child: DriveRestoreStatusBanner(
              phase: DriveRestoreBannerPhase.done,
              driveName: 'Backup A',
              filesRestored: 42,
              completedSteps: const {DriveRestoreChecklistStep.backupKey},
              onToggleStep: toggled.add,
              onOpenStep: opened.add,
              onDismiss: () => dismissed++,
            ),
          ),
          size: size,
        );

        expect(find.text('Your files are back'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('drive_restore_what_did_not_return')),
          findsOneWidget,
        );
        expect(find.textContaining('trash, version history'), findsOneWidget);
        expect(find.text('Turn backups back on'), findsOneWidget);
        expect(find.text('Everyone signs in again'), findsOneWidget);
        expect(find.text('Turn remote access back on'), findsOneWidget);
        expect(find.text('Check the Backup Key'), findsOneWidget);
        expect(find.text('Dismiss for now'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expectNoClippedText(tester);

        for (final step in DriveRestoreChecklistStep.values) {
          final checkFinder = find.byKey(
            ValueKey('drive_restore_checklist_check_${step.keySuffix}'),
          );
          await tester.ensureVisible(checkFinder);
          await tester.tap(checkFinder);
          final openFinder = find.byKey(
            ValueKey('drive_restore_checklist_open_${step.keySuffix}'),
          );
          await tester.ensureVisible(openFinder);
          await tester.tap(openFinder);
        }
        final dismissFinder = find.byKey(
          const ValueKey('drive_restore_status_dismiss'),
        );
        await tester.ensureVisible(dismissFinder);
        await tester.tap(dismissFinder);

        expect(toggled, DriveRestoreChecklistStep.values);
        expect(opened, DriveRestoreChecklistStep.values);
        expect(dismissed, 1);
      },
    );
  });
}
