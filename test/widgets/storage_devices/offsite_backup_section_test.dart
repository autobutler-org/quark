import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/offsite_backup_controller.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/storage_devices/offsite_backup_section.dart';

/// #5387: the off-site copy on the Storage tab, in plain words, with only
/// the actions that make sense for its state.
void main() {
  late OffsiteBackupStatus onQuark;
  late List<String> calls;
  Object? refuse;
  Object? refuseTurnOff;

  Future<void> pump(WidgetTester tester) async {
    final events = StreamController<FileEvent>.broadcast(sync: true);
    addTearDown(events.close);
    final controller = OffsiteBackupController(
      get: () async => refuse == null ? onQuark : throw refuse!,
      save: (settings, {required password}) async => onQuark,
      remove: ({required password}) async {
        calls.add('remove $password');
        if (refuseTurnOff case final error?) throw error;
        onQuark = const OffsiteBackupStatus(
          configured: false,
          state: OffsiteCopyState.notSetUp,
        );
      },
      backUpNow: () async {
        calls.add('backUpNow');
        onQuark = const OffsiteBackupStatus(
          configured: true,
          state: OffsiteCopyState.copying,
        );
      },
      events: events.stream,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: OffsiteBackupSection(
              controller: controller,
              now: () => DateTime(2026, 12, 3, 9),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder key(String name) => find.byKey(ValueKey(name));

  setUp(() {
    calls = [];
    refuse = null;
    refuseTurnOff = null;
    onQuark = const OffsiteBackupStatus(
      configured: false,
      state: OffsiteCopyState.notSetUp,
    );
  });

  testWidgets('a Quark with no bucket offers only Set up', (tester) async {
    await pump(tester);

    expect(find.text('Not set up'), findsOneWidget);
    expect(key('offsite_backup_set_up'), findsOneWidget);
    expect(key('offsite_backup_back_up_now'), findsNothing);
    expect(key('offsite_backup_turn_off'), findsNothing);

    await tester.tap(key('offsite_backup_set_up'));
    await tester.pumpAndSettle();
    expect(key('offsite_setup_submit'), findsOneWidget);
  });

  testWidgets('says when the last copy was and starts one on request', (
    tester,
  ) async {
    onQuark = OffsiteBackupStatus(
      configured: true,
      state: OffsiteCopyState.current,
      lastCopyAt: DateTime(2026, 12, 3, 3, 12),
      nextCopyAt: DateTime(2026, 12, 4, 1),
    );
    await pump(tester);

    expect(find.text('Last copy: today at 3:12 AM'), findsOneWidget);
    expect(find.text('Next copy tomorrow at 1:00 AM.'), findsOneWidget);
    expect(key('offsite_backup_set_up'), findsNothing);

    await tester.tap(key('offsite_backup_back_up_now'));
    await tester.pump();
    await tester.pump();

    expect(calls, ['backUpNow']);
    expect(find.text('Making the first copy'), findsOneWidget);
    expect(key('offsite_backup_back_up_now'), findsNothing);
  });

  testWidgets('a stopped copy says why and what to do', (tester) async {
    onQuark = OffsiteBackupStatus(
      configured: true,
      state: OffsiteCopyState.failed,
      failure: OffsiteFailure.full,
      lastCopyAt: DateTime(2026, 12, 2, 3),
    );
    await pump(tester);

    expect(find.text('The copy has stopped'), findsOneWidget);
    expect(find.textContaining('Your storage is full'), findsOneWidget);
    expect(find.textContaining('Last copy: yesterday'), findsOneWidget);
  });

  testWidgets('Turn off asks for the login password first', (tester) async {
    onQuark = const OffsiteBackupStatus(
      configured: true,
      state: OffsiteCopyState.waiting,
    );
    await pump(tester);

    await tester.tap(key('offsite_backup_turn_off'));
    await tester.pumpAndSettle();
    await tester.tap(key('offsite_turn_off_confirm'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty, reason: 'no password was typed');
    await tester.tap(key('offsite_turn_off_cancel'));
    await tester.pumpAndSettle();
    expect(key('offsite_turn_off_password'), findsNothing);
    expect(calls, isEmpty);

    await tester.tap(key('offsite_backup_turn_off'));
    await tester.pumpAndSettle();
    await tester.enterText(key('offsite_turn_off_password'), 'pw');
    await tester.pump();
    await tester.tap(key('offsite_turn_off_confirm'));
    await tester.pumpAndSettle();

    expect(calls, ['remove pw']);
    expect(key('offsite_turn_off_password'), findsNothing);
    expect(find.text('Not set up'), findsOneWidget);
  });

  testWidgets('a wrong password says so and leaves the copy on', (
    tester,
  ) async {
    onQuark = const OffsiteBackupStatus(
      configured: true,
      state: OffsiteCopyState.waiting,
    );
    refuseTurnOff = const MessageException('That password is wrong.');
    await pump(tester);

    await tester.tap(key('offsite_backup_turn_off'));
    await tester.pumpAndSettle();
    await tester.enterText(key('offsite_turn_off_password'), 'nope');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.text('That password is wrong.'), findsOneWidget);
    expect(key('offsite_turn_off_password'), findsOneWidget);
    await tester.tap(key('offsite_turn_off_cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Not set up'), findsNothing);
    expect(key('offsite_backup_turn_off'), findsOneWidget);
  });

  testWidgets('a failed read is one sentence, never the exception', (
    tester,
  ) async {
    refuse = const ApiException(500, 'GET /storage/offsite');
    await pump(tester);

    expect(key('offsite_backup_error'), findsOneWidget);
    expect(find.textContaining('ApiException'), findsNothing);
    expect(find.textContaining('/storage/offsite'), findsNothing);
    expect(key('offsite_backup_set_up'), findsNothing);
  });
}
