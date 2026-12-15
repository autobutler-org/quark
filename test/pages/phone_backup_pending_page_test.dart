import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/pages/phone_backup_pending_page.dart';
import 'package:quark/services/phone_backup_background.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// The list of this phone's photos and videos that are not on the Quark yet
/// (#4452): the library less the ledger, each with its state.
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);
  final backUpNow = find.byKey(
    const ValueKey('phone_backup_pending_back_up_now'),
  );

  late InMemoryPhoneBackupLedger ledger;
  late PhoneBackupSettings settings;
  late PhoneBackupAccess access;
  late List<PhoneBackupAsset> library;
  late List<String> opened;

  setUp(() {
    ledger = InMemoryPhoneBackupLedger();
    settings = const PhoneBackupSettings(
      enabled: true,
      serial: '',
      phoneName: 'Pixel 8',
    );
    access = PhoneBackupAccess.full;
    library = [
      for (final (id, year) in [('old', 2023), ('new', 2026), ('held', 2025)])
        PhoneBackupAsset(
          id: id,
          modified: DateTime(2024),
          created: DateTime(year, 3, 9),
        ),
    ];
    opened = [];
  });

  Future<void> hold(String id, {DateTime? created}) => ledger.record(
    PhoneBackupLedgerEntry(
      assetId: id,
      part: PhoneBackupFile.mainPart,
      modified: DateTime(2024),
      size: 10,
      sha256: 'sha-$id',
      path: '',
      created: created,
    ),
  );

  Future<PhoneBackupController> pumpPage(
    WidgetTester tester,
    Size size, {
    Future<Set<String>> Function(List<String> hashes)? knownHashes,
  }) async {
    setViewport(tester, size);
    final controller = PhoneBackupController(
      background: const _NoBackground(),
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      access: ({bool request = false}) async => access,
      knownHashes: knownHashes ?? (hashes) async => hashes.toSet(),
      listDevices: () async => const [],
      listAssets: () async => library,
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
      MaterialApp(home: PhoneBackupPendingPage(controller: controller)),
    );
    await tester.pumpAndSettle();
    return controller;
  }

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

  testBothViewports('lists what is not on the Quark, newest first', (
    tester,
    size,
  ) async {
    await hold('held');
    await ledger.recordFailure(
      PhoneBackupFailure(
        assetId: 'old',
        reason: PhoneBackupFailureReason.refused,
        at: DateTime(2026, 12, 2),
      ),
    );

    await pumpPage(tester, size);

    expect(find.text(PhoneBackupText.pendingTitle), findsOneWidget);
    expect(find.text('2 not on the Quark yet'), findsOneWidget);
    final newTile = find.byKey(const ValueKey('phone_backup_pending_new'));
    final oldTile = find.byKey(const ValueKey('phone_backup_pending_old'));
    expect(newTile, findsOneWidget);
    expect(oldTile, findsOneWidget);
    expect(
      find.byKey(const ValueKey('phone_backup_pending_held')),
      findsNothing,
    );
    expect(
      tester.getTopLeft(newTile).dx,
      lessThan(tester.getTopLeft(oldTile).dx),
    );
    expect(find.text('Waiting'), findsOneWidget);
    expect(
      find.text(Errors.phoneBackupFailure(PhoneBackupFailureReason.refused)),
      findsOneWidget,
    );
  });

  testBothViewports('says when nothing is left, with the newest date', (
    tester,
    size,
  ) async {
    for (final asset in library) {
      await hold(asset.id, created: asset.created);
    }

    await pumpPage(tester, size);

    expect(
      find.byKey(const ValueKey('phone_backup_pending_empty')),
      findsOneWidget,
    );
    expect(
      find.textContaining('Every photo and video on this phone is on your'),
      findsOneWidget,
    );
    expect(find.textContaining('March 9, 2026'), findsOneWidget);
    expect(backUpNow, findsNothing);
  });

  testBothViewports('says it can only check what it was allowed to see', (
    tester,
    size,
  ) async {
    access = PhoneBackupAccess.limited;

    await pumpPage(tester, size);

    expect(find.text(PhoneBackupText.pendingLimited), findsOneWidget);
    expect(find.text('3 not on the Quark yet'), findsOneWidget);
  });

  testWidgets('says so when the phone allows no photos', (tester) async {
    access = PhoneBackupAccess.denied;

    await pumpPage(tester, wideViewport);

    expect(find.text(PhoneBackupText.noAccess), findsOneWidget);
    expect(find.text(PhoneBackupText.pendingUnknown), findsOneWidget);
  });

  testBothViewports(
    'shows items deleted on the Quark and lets Back up now re-upload them (#4736)',
    (tester, size) async {
      for (final asset in library) {
        await hold(asset.id, created: asset.created);
      }

      await pumpPage(
        tester,
        size,
        knownHashes: (hashes) async =>
            {'sha-old', 'sha-held'}.intersection(hashes.toSet()),
      );

      expect(find.text('1 not on the Quark yet'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('phone_backup_pending_new')),
        findsOneWidget,
      );
      expect(find.text('Deleted on Quark'), findsOneWidget);

      await tester.tap(backUpNow);
      await tester.pumpAndSettle();

      expect(opened, ['new']);
    },
  );

  testBothViewports(
    'keeps held items out of pending with an unverified note when offline (#4736)',
    (tester, size) async {
      for (final asset in library) {
        await hold(asset.id, created: asset.created);
      }

      await pumpPage(
        tester,
        size,
        knownHashes: (_) async => throw Exception('offline'),
      );

      expect(
        find.byKey(const ValueKey('phone_backup_pending_empty')),
        findsOneWidget,
      );
      expect(
        find.textContaining(PhoneBackupText.unverifiedOffline),
        findsOneWidget,
      );
    },
  );

  testWidgets('Back up now runs for everything shown', (tester) async {
    await hold('held');
    await pumpPage(tester, wideViewport);

    await tester.tap(backUpNow);
    await tester.pumpAndSettle();

    expect(opened, unorderedEquals(['new', 'old']));
  });

  testWidgets('tapping a failed item retries just that item', (tester) async {
    await ledger.recordFailure(
      PhoneBackupFailure(
        assetId: 'old',
        reason: PhoneBackupFailureReason.refused,
        at: DateTime(2026, 12, 2),
      ),
    );
    await pumpPage(tester, wideViewport);

    await tester.tap(find.byKey(const ValueKey('phone_backup_pending_new')));
    await tester.pumpAndSettle();
    expect(opened, isEmpty, reason: 'a waiting item is not a button');

    await tester.tap(find.byKey(const ValueKey('phone_backup_pending_old')));
    await tester.pumpAndSettle();
    expect(opened, ['old']);
  });

  testWidgets('Back up now is off while backup is off', (tester) async {
    settings = const PhoneBackupSettings();

    await pumpPage(tester, wideViewport);

    expect(find.text(PhoneBackupText.off), findsOneWidget);
    expect(tester.widget<FilledButton>(backUpNow).onPressed, isNull);
  });

  testWidgets('does not spin forever when signed out', (tester) async {
    setViewport(tester, wideViewport);
    final controller = PhoneBackupController(
      background: const _NoBackground(),
      openLedger: (_) async => ledger,
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => settings,
      access: ({bool request = false}) async => access,
      knownHashes: (hashes) async => hashes.toSet(),
      listDevices: () async => const [],
      listAssets: () async => library,
      thumbnail: (_) async => null,
      account: () => null,
      isSupported: () => true,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(home: PhoneBackupPendingPage(controller: controller)),
    );
    await tester.pumpAndSettle();

    expect(find.text(PhoneBackupText.pendingUnknown), findsOneWidget);
    expect(find.byType(QuarkLoader), findsNothing);
  });
}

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
