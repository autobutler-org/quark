import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/computer_backup_status_controller.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/widgets/settings/computer_backup_status_section.dart';

import '../../support/computer_backup_fakes.dart';
import '../../support/tap_target_guidelines.dart';

/// The account's other computers in Settings (#5579).
void main() {
  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('lists computers and removes one ($size)', (tester) async {
      setViewport(tester, size);
      final removed = <String>[];
      final controller = ComputerBackupStatusController(
        list: () async => [
          fakeComputerBackup('den', name: 'Den'),
          fakeComputerBackup(
            'attic',
            name: 'Attic',
            state: ComputerBackupState.offline,
            reportedAt: DateTime(2026, 12, 20, 9),
          ),
        ],
        remove: (id) async => removed.add(id),
        deviceId: () async => 'phone',
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ComputerBackupStatusSection(
                controller: controller,
                isOnComputer: false,
                now: () => DateTime(2026, 12, 26, 9),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Computers that back up folders'), findsNothing);

      await controller.load();
      await tester.pumpAndSettle();
      expect(find.text('Computers that back up folders'), findsOneWidget);
      expect(find.text('Den: all 12 files were safe'), findsOneWidget);
      expect(find.text("Attic hasn't checked in for 6 days"), findsOneWidget);
      expect(find.textContaining('on Dec 20, 2026'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final forget = find.byKey(const ValueKey('backup_status_forget_den'));
      Future<void> answer(String key) async {
        await tester.ensureVisible(forget);
        await tester.tap(forget);
        await tester.pumpAndSettle();
        expect(find.text('Remove Den from the list?'), findsOneWidget);
        expect(find.textContaining('stay on your Quark'), findsOneWidget);
        await tester.tap(find.byKey(ValueKey('computer_backup_forget_$key')));
        await tester.pumpAndSettle();
      }

      await answer('cancel');
      expect(removed, isEmpty);
      await answer('confirm');
      expect(removed, ['den']);
      expect(forget, findsNothing);
    });
  }
}
