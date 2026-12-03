import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The photos and videos a phone could not back up (#4166), each with
/// Retry, under Retry all.
void main() {
  const failures = [
    PhoneBackupFailureItem(
      id: 'asset-1',
      name: 'IMG_0042.HEIC',
      reason: "This phone couldn't open it",
    ),
    PhoneBackupFailureItem(
      id: 'asset-2',
      name:
          'A_very_long_file_name_that_would_never_fit_on_a_narrow_phone_screen'
          '_without_being_cut_short.MOV',
      reason: "Your Quark didn't accept it",
    ),
  ];

  Future<void> pumpList(
    WidgetTester tester, {
    Size size = wideViewport,
    List<PhoneBackupFailureItem> items = failures,
    bool isRetrying = false,
    List<String>? events,
  }) => pumpAt(
    tester,
    SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: PhoneBackupFailureList(
        failures: items,
        thumbnailBuilder: (context, item) =>
            ColoredBox(key: ValueKey('thumb_${item.id}'), color: Colors.grey),
        onRetry: (id) => events?.add('retry $id'),
        onRetryAll: () => events?.add('retry all'),
        isRetrying: isRetrying,
      ),
    ),
    size: size,
  );

  testBothViewports('lists each failure with its thumbnail and reason', (
    tester,
    size,
  ) async {
    await pumpList(tester, size: size);

    expect(find.text("2 items couldn't be backed up"), findsOneWidget);
    expect(find.text('IMG_0042.HEIC'), findsOneWidget);
    expect(find.text("This phone couldn't open it"), findsOneWidget);
    expect(find.text("Your Quark didn't accept it"), findsOneWidget);
    expect(find.byKey(const ValueKey('thumb_asset-1')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('phone_backup_failure_asset-2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('phone_backup_retry_asset-2')),
      findsOneWidget,
    );
  });

  testWidgets('one failure is counted in the singular', (tester) async {
    await pumpList(tester, items: [failures.first]);

    expect(find.text("1 item couldn't be backed up"), findsOneWidget);
  });

  testWidgets('Retry hands back the item and Retry all calls out', (
    tester,
  ) async {
    final events = <String>[];
    await pumpList(tester, events: events);

    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_asset-1')));
    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_all')));

    expect(events, ['retry asset-1', 'retry all']);
  });

  testWidgets('a retry in progress disables every button', (tester) async {
    final events = <String>[];
    await pumpList(tester, events: events, isRetrying: true);

    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_asset-1')));
    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_all')));

    expect(events, isEmpty);
  });

  testWidgets('takes no room with nothing to list', (tester) async {
    await pumpList(tester, items: const []);

    expect(find.byKey(const ValueKey('phone_backup_failures')), findsNothing);
  });
}
