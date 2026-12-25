import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The confirmation says what comes back, asks about a drive that is not
/// plugged in, and waits visibly while the restore runs.
void main() {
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
    await tester.tap(find.byKey(const ValueKey('drive_restore_confirm_back')));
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
}
