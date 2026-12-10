import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The photos and videos on a phone that are not on the Quark yet (#4452),
/// each over its state, with Back up now.
void main() {
  const items = [
    PhoneBackupPendingItem(id: 'asset-1', state: 'Uploading'),
    PhoneBackupPendingItem(id: 'asset-2', state: 'Waiting'),
    PhoneBackupPendingItem(
      id: 'asset-3',
      state:
          'A reason long enough that it would never fit under a thumbnail on '
          'a narrow phone',
      isFailed: true,
    ),
  ];
  final backUpNow = find.byKey(
    const ValueKey('phone_backup_pending_back_up_now'),
  );

  Future<void> pumpGrid(
    WidgetTester tester, {
    Size size = wideViewport,
    List<PhoneBackupPendingItem> shown = items,
    String? note,
    String? error,
    bool isRunning = false,
    bool isLoading = false,
    List<String>? events,
  }) => pumpAt(
    tester,
    PhoneBackupPendingGrid(
      title: '${shown.length} not on the Quark yet',
      items: shown,
      thumbnailBuilder: (context, item) =>
          ColoredBox(key: ValueKey('thumb_${item.id}'), color: Colors.grey),
      emptyMessage: 'Every photo and video on this phone is on your Quark.',
      note: note,
      error: error,
      onBackUpNow: () => events?.add('back up now'),
      onRetry: (id) => events?.add('retry $id'),
      isRunning: isRunning,
      isLoading: isLoading,
    ),
    size: size,
  );

  testBothViewports('shows each item with its thumbnail and state', (
    tester,
    size,
  ) async {
    await pumpGrid(tester, size: size, note: 'Only some photos.');

    expect(find.text('3 not on the Quark yet'), findsOneWidget);
    expect(find.text('Only some photos.'), findsOneWidget);
    expect(find.text('Uploading'), findsOneWidget);
    expect(find.text('Waiting'), findsOneWidget);
    expect(find.byKey(const ValueKey('thumb_asset-1')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('phone_backup_pending_asset-3')),
      findsOneWidget,
    );
    expect(backUpNow, findsOneWidget);
  });

  testBothViewports('says so in a sentence when nothing is left', (
    tester,
    size,
  ) async {
    await pumpGrid(tester, size: size, shown: const []);

    expect(
      find.byKey(const ValueKey('phone_backup_pending_empty')),
      findsOneWidget,
    );
    expect(backUpNow, findsNothing);
  });

  testBothViewports('shows a loader while the library is read', (
    tester,
    size,
  ) async {
    await pumpGrid(tester, size: size, shown: const [], isLoading: true);

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(
      find.byKey(const ValueKey('phone_backup_pending_empty')),
      findsNothing,
    );
  });

  testWidgets('shows an error', (tester) async {
    await pumpGrid(tester, error: "Couldn't read the photos on this phone.");

    expect(
      find.byKey(const ValueKey('phone_backup_pending_error')),
      findsOneWidget,
    );
  });

  testWidgets('Back up now and a failed item call back', (tester) async {
    final events = <String>[];
    await pumpGrid(tester, events: events);

    await tester.tap(backUpNow);
    await tester.tap(
      find.byKey(const ValueKey('phone_backup_pending_asset-2')),
    );
    await tester.tap(
      find.byKey(const ValueKey('phone_backup_pending_asset-3')),
    );

    expect(events, ['back up now', 'retry asset-3']);
  });

  testWidgets('nothing calls back while a backup is going', (tester) async {
    final events = <String>[];
    await pumpGrid(tester, events: events, isRunning: true);

    await tester.tap(backUpNow);
    await tester.tap(
      find.byKey(const ValueKey('phone_backup_pending_asset-3')),
    );

    expect(events, isEmpty);
  });
}
