import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The backup confidence list (#3569): one card a device, each leading with
/// what the Quark can honestly say about it.
void main() {
  BackupDeviceItem device(
    BackupDeviceStatus status, {
    String id = 'phone',
    int photoCount = 812,
    DateTime? lastCopiedAt,
    DateTime? newestPhotoAt,
    int? libraryCount,
    bool copied = true,
  }) => BackupDeviceItem(
    id: id,
    name: 'iPhone or iPad',
    status: status,
    photoCount: photoCount,
    lastCopiedAt: copied ? lastCopiedAt ?? DateTime(2026, 11, 2) : null,
    newestPhotoAt: newestPhotoAt,
    libraryCount: libraryCount,
    libraryCheckedAt: libraryCount == null ? null : DateTime(2026, 12, 1),
  );

  Future<void> pumpList(
    WidgetTester tester, {
    Size size = wideViewport,
    List<BackupDeviceItem> devices = const [],
    bool isLoading = false,
    String? error,
    ValueChanged<String>? onForget,
    String? forgettingId,
  }) => pumpAt(
    tester,
    BackupDeviceList(
      devices: devices,
      isLoading: isLoading,
      error: error,
      onForget: onForget,
      forgettingId: forgettingId,
    ),
    size: size,
  );

  /// The sentence on the card of [id], scrolled to first: the list builds
  /// only what is on screen.
  Future<String> statusOf(WidgetTester tester, String id) async {
    final sentence = find.byKey(ValueKey('backup_device_status_$id'));
    await tester.scrollUntilVisible(sentence, 200);
    return tester.widget<Text>(sentence).data!;
  }

  testBothViewports('shows every status without overflowing', (
    tester,
    size,
  ) async {
    await pumpList(
      tester,
      size: size,
      devices: [
        device(
          BackupDeviceStatus.newerOnDevice,
          id: 'newer',
          libraryCount: 1240,
          newestPhotoAt: DateTime(2026, 11, 1),
        ),
        device(BackupDeviceStatus.stale, id: 'stale'),
        device(BackupDeviceStatus.cannotCheck, id: 'unknown'),
        device(BackupDeviceStatus.upToDate, id: 'fine', libraryCount: 812),
      ],
      onForget: (_) {},
    );
    expect(tester.takeException(), isNull);
    expect(await statusOf(tester, 'newer'), contains('not yet on the Quark'));
    expect(await statusOf(tester, 'stale'), contains('No photos copied'));
    expect(await statusOf(tester, 'stale'), contains('Nov 2, 2026'));
    expect(await statusOf(tester, 'unknown'), startsWith("Can't check"));
    expect(await statusOf(tester, 'fine'), startsWith('Nothing new'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('lists the facts behind the sentence', (tester) async {
    await pumpList(
      tester,
      devices: [
        device(
          BackupDeviceStatus.newerOnDevice,
          libraryCount: 1240,
          newestPhotoAt: DateTime(2026, 11, 1),
        ),
      ],
    );
    expect(find.text('Last copied to the Quark: Nov 2, 2026'), findsOneWidget);
    expect(
      find.text('812 photos from this device are on the Quark'),
      findsOneWidget,
    );
    expect(
      find.text('Newest photo on the Quark: taken Nov 1, 2026'),
      findsOneWidget,
    );
    expect(
      find.text('1240 photos on the device itself, as of Dec 1, 2026'),
      findsOneWidget,
    );
  });

  testWidgets('claims no library count or newest date it does not have', (
    tester,
  ) async {
    await pumpList(tester, devices: [device(BackupDeviceStatus.cannotCheck)]);
    expect(find.textContaining('on the device itself'), findsNothing);
    expect(
      find.text('Newest photo on the Quark: not known yet'),
      findsOneWidget,
    );
  });

  testWidgets('a device that copied nothing says so', (tester) async {
    await pumpList(
      tester,
      devices: [
        device(
          BackupDeviceStatus.newerOnDevice,
          photoCount: 0,
          copied: false,
          libraryCount: 40,
        ),
      ],
    );
    expect(
      await statusOf(tester, 'phone'),
      "This device's photos are not yet on the Quark",
    );
    expect(find.textContaining('Last copied'), findsNothing);
    expect(find.textContaining('Newest photo'), findsNothing);
  });

  testWidgets('Remove hands back the device id, and waits while removing', (
    tester,
  ) async {
    final forgotten = <String>[];
    await pumpList(
      tester,
      devices: [device(BackupDeviceStatus.stale)],
      onForget: forgotten.add,
    );
    await tester.tap(find.byKey(const ValueKey('backup_device_forget_phone')));
    expect(forgotten, ['phone']);

    await pumpList(
      tester,
      devices: [device(BackupDeviceStatus.stale)],
      onForget: forgotten.add,
      forgettingId: 'phone',
    );
    await tester.tap(find.byKey(const ValueKey('backup_device_forget_phone')));
    expect(forgotten, ['phone']);
  });

  testWidgets('no Remove without a handler', (tester) async {
    await pumpList(tester, devices: [device(BackupDeviceStatus.stale)]);
    expect(
      find.byKey(const ValueKey('backup_device_forget_phone')),
      findsNothing,
    );
  });

  testBothViewports('loading, empty and error each render', (
    tester,
    size,
  ) async {
    await pumpList(tester, size: size, isLoading: true);
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpList(tester, size: size);
    expect(
      find.byKey(const ValueKey('backup_device_list_empty')),
      findsOneWidget,
    );

    await pumpList(tester, size: size, error: "Couldn't check your backup.");
    expect(find.text("Couldn't check your backup."), findsOneWidget);
    expect(
      find.byKey(const ValueKey('backup_device_list_empty')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}
