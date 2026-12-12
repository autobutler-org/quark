import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The Photos storage view's totals (#4189): photos and videos per drive,
/// per account for an admin, and the ways to win space back.
void main() {
  const gib = 1 << 30;
  const internal = MediaUsageItem(
    id: 'internal',
    label: 'Internal storage',
    photoBytes: 10 * gib,
    photoCount: 4200,
    videoBytes: 30 * gib,
    videoCount: 1,
  );
  const usb = MediaUsageItem(
    id: 'usb',
    label: 'A USB drive with a very long name that should not overflow a phone',
    photoBytes: 512,
    photoCount: 1,
  );

  Future<void> pumpSummary(
    WidgetTester tester, {
    Size size = wideViewport,
    List<MediaUsageItem> drives = const [internal, usb],
    List<AccountUsageItem> accounts = const [],
    int trashBytes = 0,
    List<String>? events,
  }) => pumpAt(
    tester,
    SingleChildScrollView(
      child: PhotoStorageSummary(
        drives: drives,
        accounts: accounts,
        trashBytes: trashBytes,
        onOpenTrash: () => events?.add('trash'),
        onOpenDuplicates: () => events?.add('duplicates'),
        onOpenCleanup: () => events?.add('cleanup'),
      ),
    ),
    size: size,
  );

  testBothViewports('shows photos and videos per drive', (tester, size) async {
    await pumpSummary(tester, size: size);

    expect(
      find.byKey(const ValueKey('photo_storage_drive_internal')),
      findsOneWidget,
    );
    expect(find.text('Photos: 10 GB · 4200 photos'), findsOneWidget);
    expect(find.text('Videos: 30 GB · 1 video'), findsOneWidget);
    expect(find.text('Photos: 512 B · 1 photo'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows each account to an admin', (tester, size) async {
    await pumpSummary(
      tester,
      size: size,
      accounts: const [
        AccountUsageItem(id: 'alice', name: 'alice', drives: [internal]),
        AccountUsageItem(id: '', name: 'No owner', drives: [usb]),
      ],
    );

    expect(find.text('By account'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_storage_account_alice')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('photo_storage_account_alice_internal')),
      findsOneWidget,
    );
    expect(find.text('No owner'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides the account section without accounts', (tester) async {
    await pumpSummary(tester);
    expect(find.text('By account'), findsNothing);
  });

  testWidgets('says so when there is nothing', (tester) async {
    await pumpSummary(tester, drives: const []);
    expect(find.byKey(const ValueKey('photo_storage_empty')), findsOneWidget);
  });

  testWidgets('the trash line shows what it holds, and each link opens', (
    tester,
  ) async {
    final events = <String>[];
    await pumpSummary(tester, trashBytes: 2 * gib, events: events);

    expect(find.text('2.0 GB in the trash'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_storage_trash')));
    await tester.tap(find.byKey(const ValueKey('photo_storage_duplicates')));
    await tester.tap(find.byKey(const ValueKey('photo_storage_cleanup')));
    expect(events, ['trash', 'duplicates', 'cleanup']);
  });

  testWidgets('an empty trash has no line', (tester) async {
    await pumpSummary(tester);
    expect(find.byKey(const ValueKey('photo_storage_trash')), findsNothing);
  });
}
