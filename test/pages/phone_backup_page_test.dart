import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/pages/phone_backup_page.dart';
import 'package:quark/services/phone_backup_background.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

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

  Future<PhoneBackupController> pumpPage(
    WidgetTester tester,
    Size size, {
    Future<List<PhoneBackupAsset>> Function()? listAssets,
    Future<Uint8List?> Function(String assetId)? thumbnail,
    Future<Set<String>> Function(List<String> hashes)? knownHashes,
    bool settle = true,
  }) async {
    setViewport(tester, size);
    final controller = PhoneBackupController(
      background: const _NoBackground(),
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      access: ({bool request = false}) async => PhoneBackupAccess.full,
      knownHashes: knownHashes ?? (hashes) async => hashes.toSet(),
      listDevices: () async => const [],
      listAssets:
          listAssets ??
          () async => [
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
      thumbnail: thumbnail ?? (_) async => null,
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isSupported: () => true,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(home: PhoneBackupPage(controller: controller)),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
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
    final assets = [
      for (var i = 0; i < 3400; i++)
        PhoneBackupAsset(
          id: 'a-$i',
          modified: DateTime(2024),
          created: i == 0 ? DateTime(2026, 11, 24) : DateTime(2024),
        ),
    ];
    for (var i = 0; i < 3398; i++) {
      await ledger.record(
        PhoneBackupLedgerEntry(
          assetId: 'a-$i',
          part: PhoneBackupFile.mainPart,
          modified: DateTime(2024),
          size: 10,
          sha256: 'sha-a-$i',
          path: '',
          created: assets[i].created,
        ),
      );
    }
    await ledger.recordRun(
      PhoneBackupRun(
        at: DateTime.now().subtract(const Duration(hours: 2)),
        finished: true,
        total: 3400,
        backedUp: 3398,
        waitingOnICloud: 12,
      ),
    );

    await pumpPage(tester, size, listAssets: () async => assets);

    expect(find.text(PhoneBackupText.title), findsOneWidget);
    expect(find.text('2 hours ago'), findsOneWidget);
    expect(find.text('3,398'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.textContaining('Nov 24'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    expect(find.text(PhoneBackupText.catchUpWarning), findsNothing);
    expect(find.byKey(const ValueKey('phone_backup_failures')), findsNothing);
  });

  testBothViewports(
    'reconciles counts when a file is deleted on the Quark (#4736)',
    (tester, size) async {
      for (final id in ['asset-1', 'asset-2']) {
        await ledger.record(
          PhoneBackupLedgerEntry(
            assetId: id,
            part: PhoneBackupFile.mainPart,
            modified: DateTime(2024),
            size: 10,
            sha256: 'sha-$id',
            path: 'Phone backup/$id.jpg',
          ),
        );
      }

      await pumpPage(
        tester,
        size,
        knownHashes: (hashes) async =>
            {'sha-asset-1'}.intersection(hashes.toSet()),
      );

      final summary = tester.widget<PhoneBackupSummary>(
        find.byType(PhoneBackupSummary),
      );
      expect(summary.backedUp, 1);
      expect(summary.remaining, 1);
      expect(find.text('1 not on the Quark yet'), findsOneWidget);
    },
  );

  testBothViewports(
    'shows unverified note and keeps local counts when offline (#4736)',
    (tester, size) async {
      for (final id in ['asset-1', 'asset-2']) {
        await ledger.record(
          PhoneBackupLedgerEntry(
            assetId: id,
            part: PhoneBackupFile.mainPart,
            modified: DateTime(2024),
            size: 10,
            sha256: 'sha-$id',
            path: 'Phone backup/$id.jpg',
          ),
        );
      }

      await pumpPage(
        tester,
        size,
        knownHashes: (_) async => throw Exception('offline'),
      );

      expect(
        find.byKey(const ValueKey('phone_backup_unverified_note')),
        findsOneWidget,
      );
      expect(find.text(PhoneBackupText.unverifiedOffline), findsOneWidget);
      final summary = tester.widget<PhoneBackupSummary>(
        find.byType(PhoneBackupSummary),
      );
      expect(summary.backedUp, 2);
      expect(summary.remaining, 0);
    },
  );

  testBothViewports('counts what is not on the Quark yet', (
    tester,
    size,
  ) async {
    await pumpPage(tester, size);

    expect(
      find.byKey(const ValueKey('phone_backup_pending_row')),
      findsOneWidget,
    );
    expect(find.text('2 not on the Quark yet'), findsOneWidget);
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
      background: const _NoBackground(),
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      access: ({bool request = false}) async => PhoneBackupAccess.full,
      knownHashes: (hashes) async => hashes.toSet(),
      listDevices: () async => const [],
      listAssets: () async => [
        PhoneBackupAsset(
          id: 'asset-1',
          modified: DateTime(2024),
          created: DateTime(2024),
        ),
      ],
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

  testWidgets('Retry and Retry all are disabled while backup is off', (
    tester,
  ) async {
    final assets = [
      for (var i = 1; i <= 10; i++)
        PhoneBackupAsset(
          id: 'asset-$i',
          modified: DateTime(2024),
          created: DateTime(2024),
        ),
    ];
    for (var i = 3; i <= 10; i++) {
      await ledger.record(
        PhoneBackupLedgerEntry(
          assetId: 'asset-$i',
          part: PhoneBackupFile.mainPart,
          modified: DateTime(2024),
          size: 10,
          sha256: 'sha-asset-$i',
          path: '',
        ),
      );
    }
    await ledger.recordRun(
      PhoneBackupRun(
        at: DateTime.now().subtract(const Duration(hours: 1)),
        finished: true,
        total: 10,
        backedUp: 8,
      ),
    );
    await failed('asset-1', 'IMG_0042.HEIC');
    settings = const PhoneBackupSettings();

    await pumpPage(tester, wideViewport, listAssets: () async => assets);

    final retryButton = tester.widget<TextButton>(
      find.byKey(const ValueKey('phone_backup_retry_asset-1')),
    );
    final retryAllButton = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('phone_backup_retry_all')),
    );
    expect(retryButton.onPressed, isNull);
    expect(retryAllButton.onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_asset-1')));
    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_all')));
    await tester.pumpAndSettle();

    expect(opened, isEmpty);
    expect(find.text('8'), findsOneWidget);
  });

  testWidgets('Retry and Retry all disable immediately while a run starts', (
    tester,
  ) async {
    await failed('asset-1', 'IMG_0042.HEIC');
    final listing = Completer<List<PhoneBackupAsset>>();
    await pumpPage(tester, wideViewport, listAssets: () => listing.future);

    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_asset-1')));
    await tester.pump();

    final retryButton = tester.widget<TextButton>(
      find.byKey(const ValueKey('phone_backup_retry_asset-1')),
    );
    final retryAllButton = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('phone_backup_retry_all')),
    );
    expect(retryButton.onPressed, isNull);
    expect(retryAllButton.onPressed, isNull);

    listing.complete(const []);
    await tester.pumpAndSettle();
  });

  testWidgets('Retry all runs every failed item', (tester) async {
    await failed('asset-1', 'IMG_0042.HEIC');
    await failed('asset-2', 'IMG_0043.HEIC');
    await pumpPage(tester, wideViewport);

    await tester.tap(find.byKey(const ValueKey('phone_backup_retry_all')));
    await tester.pumpAndSettle();

    expect(opened, unorderedEquals(['asset-1', 'asset-2']));
  });

  testWidgets('empty and corrupt thumbnail bytes fall back to placeholder', (
    tester,
  ) async {
    await failed('asset-1', 'EMPTY.HEIC');
    await failed('asset-2', 'CORRUPT.HEIC');

    await pumpPage(
      tester,
      wideViewport,
      thumbnail: (id) async => id == 'asset-1'
          ? Uint8List(0)
          : Uint8List.fromList(const [1, 2, 3, 4]),
    );

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('phone_backup_thumbnail_asset-1')),
      findsNothing,
    );
    expect(find.byIcon(QuarkIcons.image_outlined), findsNWidgets(2));
  });

  testWidgets('removing a failure does not flash the sibling thumbnail', (
    tester,
  ) async {
    await failed('asset-1', 'IMG_0042.HEIC');
    await failed('asset-2', 'IMG_0043.HEIC');
    final secondThumb = Completer<Uint8List?>();
    var secondCalls = 0;
    final controller = await pumpPage(
      tester,
      wideViewport,
      settle: false,
      thumbnail: (id) {
        if (id == 'asset-1') return Future.value(_onePixelPng);
        secondCalls++;
        return secondThumb.future;
      },
    );

    expect(
      find.byKey(const ValueKey('phone_backup_thumbnail_asset-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('phone_backup_thumbnail_asset-2')),
      findsNothing,
    );
    expect(secondCalls, 1);

    // Clear asset-1's failure while asset-2's thumbnail is still loading.
    await ledger.record(
      PhoneBackupLedgerEntry(
        assetId: 'asset-1',
        part: PhoneBackupFile.mainPart,
        modified: DateTime(2024),
        size: 10,
        sha256: 'sha-1',
        path: '',
      ),
    );
    await controller.load();
    await tester.pump();

    expect(
      find.byKey(const ValueKey('phone_backup_thumbnail_asset-1')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('phone_backup_thumbnail_asset-2')),
      findsNothing,
      reason: 'must not reuse asset-1 thumbnail bytes while asset-2 loads',
    );
    expect(
      secondCalls,
      1,
      reason: 'keyed row preserves asset-2 thumbnail state without refetching',
    );

    secondThumb.complete(_onePixelPng);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('phone_backup_thumbnail_asset-2')),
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

class _NoBackground implements PhoneBackupBackground {
  const _NoBackground();

  @override
  bool get isAvailable => false;

  @override
  bool get canHandOff => false;

  @override
  void listen({
    required Future<bool> Function(PhoneBackupWake wake) onWake,
    required VoidCallback onStop,
  }) {}

  @override
  Future<void> schedule({
    required bool enabled,
    required bool chargingOnly,
    required bool wifiOnly,
  }) async {}

  @override
  Future<void> progress({
    required String title,
    required String text,
    required bool foreground,
  }) async {}

  @override
  Future<void> requestNotifications() async {}

  @override
  Future<bool> handOff({
    required String id,
    required String sessionId,
    required String path,
    required int offset,
    required int total,
    required bool wifiOnly,
    required Map<String, dynamic> tag,
  }) async => false;

  @override
  Future<({Set<String> inFlight, List<PhoneBackupHandOffResult> finished})>
  takeHandOffs() async => (
    inFlight: const <String>{},
    finished: const <PhoneBackupHandOffResult>[],
  );
}
