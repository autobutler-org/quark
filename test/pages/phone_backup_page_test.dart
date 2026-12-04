import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/pages/phone_backup_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/upload_session_record.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// The Phone backup screen (#4166): what is on the Quark, what failed, and
/// the week-without-a-backup warning, from the phone's ledger.
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);

  late InMemoryPhoneBackupLedger ledger;
  late PhoneBackupSettings settings;
  late List<String> opened;

  setUp(() {
    ledger = InMemoryPhoneBackupLedger();
    settings = PhoneBackupSettings(
      enabled: true,
      serial: '',
      phoneName: 'Pixel 8',
      enabledAt: DateTime.now().subtract(const Duration(days: 30)),
    );
    opened = [];
  });

  Future<PhoneBackupController> pumpPage(WidgetTester tester, Size size) async {
    setViewport(tester, size);
    final controller = PhoneBackupController(
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      access: ({bool request = false}) async => PhoneBackupAccess.full,
      listDevices: () async => const [],
      listAssets: () async => [
        for (final id in ['asset-1', 'asset-2'])
          PhoneBackupAsset(
            id: id,
            modified: DateTime(2024),
            created: DateTime(2024),
          ),
      ],
      openAsset: (asset) async {
        opened.add(asset.id);
        return const PhoneBackupUnreadable();
      },
      isOnWifi: () async => true,
      thumbnail: (_) async => null,
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isSupported: () => true,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(home: PhoneBackupPage(controller: controller)),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  Future<void> failed(String id, String name) => ledger.recordFailure(
    PhoneBackupFailure(
      assetId: id,
      reason: PhoneBackupFailureReason.refused,
      at: DateTime(2026, 12, 2),
      name: name,
    ),
  );

  /// Runs [body] against both viewports every page has to survive.
  void testBothViewports(
    String description,
    Future<void> Function(WidgetTester tester, Size size) body,
  ) {
    for (final size in [narrowViewport, wideViewport]) {
      final label = size == narrowViewport ? 'narrow' : 'wide';
      testWidgets('$description ($label)', (tester) async {
        await body(tester, size);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testBothViewports('shows the ledger: last backup, counts, newest date', (
    tester,
    size,
  ) async {
    await ledger.record(
      PhoneBackupLedgerEntry(
        assetId: 'a',
        part: PhoneBackupFile.mainPart,
        modified: DateTime(2024),
        size: 10,
        sha256: 'sha-a',
        path: '',
        created: DateTime(2026, 11, 24),
      ),
    );
    await ledger.recordRun(
      PhoneBackupRun(
        at: DateTime.now().subtract(const Duration(hours: 2)),
        finished: true,
        total: 3400,
        backedUp: 3398,
        waitingOnICloud: 12,
      ),
    );

    await pumpPage(tester, size);

    expect(find.text(PhoneBackupText.title), findsOneWidget);
    expect(find.text('2 hours ago'), findsOneWidget);
    expect(find.text('3,398'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.textContaining('Nov 24'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    expect(find.text(PhoneBackupText.catchUpWarning), findsNothing);
    expect(find.byKey(const ValueKey('phone_backup_failures')), findsNothing);
  });

  testBothViewports('lists failures with a plain reason', (tester, size) async {
    await failed('asset-1', 'IMG_0042.HEIC');
    await failed('asset-2', '');

    await pumpPage(tester, size);

    expect(find.text('IMG_0042.HEIC'), findsOneWidget);
    expect(find.text(PhoneBackupText.unnamedItem), findsOneWidget);
    expect(
      find.text(Errors.phoneBackupFailure(PhoneBackupFailureReason.refused)),
      findsNWidgets(2),
    );
  });

  testBothViewports('warns after a week without a finished backup', (
    tester,
    size,
  ) async {
    await ledger.recordRun(
      PhoneBackupRun(
        at: DateTime.now().subtract(const Duration(days: 8)),
        finished: true,
      ),
    );

    await pumpPage(tester, size);

    expect(find.text(PhoneBackupText.catchUpWarning), findsOneWidget);
  });

  testWidgets('Retry runs just that item', (tester) async {
    await failed('asset-1', 'IMG_0042.HEIC');
    await failed('asset-2', 'IMG_0043.HEIC');
    final controller = await pumpPage(tester, wideViewport);

    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_asset-1')));
    await tester.pumpAndSettle();

    // The phone still cannot open it, so it failed again, and only it.
    expect(opened, ['asset-1']);
    final failures = controller.failures;
    expect(failures, hasLength(2));
    expect(
      failures.firstWhere((f) => f.assetId == 'asset-1').reason,
      PhoneBackupFailureReason.unreadable,
    );
    expect(
      failures.firstWhere((f) => f.assetId == 'asset-2').reason,
      PhoneBackupFailureReason.refused,
    );
  });

  testWidgets('says so when backup is off', (tester) async {
    settings = const PhoneBackupSettings();

    await pumpPage(tester, wideViewport);

    expect(find.text(PhoneBackupText.off), findsOneWidget);
    expect(find.text(PhoneBackupText.catchUpWarning), findsNothing);
    expect(find.text('Not yet'), findsOneWidget);
  });

  testWidgets('shows the phone\'s thumbnail of a failed item', (tester) async {
    await failed('asset-1', 'IMG_0042.HEIC');
    setViewport(tester, wideViewport);
    final controller = PhoneBackupController(
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      access: ({bool request = false}) async => PhoneBackupAccess.full,
      listDevices: () async => const [],
      thumbnail: (_) async => _onePixelPng,
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isSupported: () => true,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(home: PhoneBackupPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('phone_backup_thumbnail_asset-1')),
      findsOneWidget,
    );
  });
}

/// A 1x1 transparent PNG.
final Uint8List _onePixelPng = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);
