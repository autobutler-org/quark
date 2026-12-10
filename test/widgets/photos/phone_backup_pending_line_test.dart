import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/router.dart';
import 'package:quark/services/phone_backup_background.dart';
import 'package:quark/services/phone_backup_ledger.dart';
import 'package:quark/utils/upload_session_record.dart';
import 'package:quark/widgets/photos/phone_backup_pending_line.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// A controller that reports whatever the test hands it.
class _FixedController extends PhoneBackupController {
  _FixedController(this._pending, {bool enabled = true})
    : _settings = PhoneBackupSettings(enabled: enabled),
      super(isSupported: () => true, account: () => null);

  final List<PhoneBackupPending>? _pending;
  final PhoneBackupSettings _settings;

  @override
  List<PhoneBackupPending>? get pending => _pending;

  @override
  PhoneBackupSettings get settings => _settings;
}

/// The Photos banner for what is not on the Quark yet (#4452).
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);
  final banner = find.byKey(const ValueKey('phone_backup_pending_banner'));

  List<PhoneBackupPending> waiting(int count) => [
    for (var i = 0; i < count; i++)
      PhoneBackupPending(
        asset: PhoneBackupAsset(
          id: 'asset-$i',
          modified: DateTime(2024),
          created: DateTime(2024),
        ),
        state: PhoneBackupItemState.waiting,
      ),
  ];

  Future<void> pumpLine(
    WidgetTester tester,
    Size size,
    List<PhoneBackupPending>? pending, {
    bool enabled = true,
  }) async {
    setViewport(tester, size);
    final controller = _FixedController(pending, enabled: enabled);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              PhoneBackupPendingLine(controller: controller),
              const Expanded(child: Placeholder()),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Runs [body] against both viewports every widget has to survive.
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

  testBothViewports('counts what is not on the Quark yet', (
    tester,
    size,
  ) async {
    await pumpLine(tester, size, waiting(1240));

    expect(banner, findsOneWidget);
    expect(find.text('1,240 not on the Quark yet'), findsOneWidget);
  });

  testBothViewports('takes no room with nothing pending', (tester, size) async {
    await pumpLine(tester, size, const []);

    expect(banner, findsNothing);
  });

  testWidgets('takes no room before the library is read', (tester) async {
    await pumpLine(tester, wideViewport, null);

    expect(banner, findsNothing);
  });

  testWidgets('takes no room while backup is off', (tester) async {
    await pumpLine(tester, wideViewport, waiting(3), enabled: false);

    expect(banner, findsNothing);
  });

  testWidgets('a tap opens the list', (tester) async {
    final controller = _FixedController(waiting(2));
    addTearDown(controller.dispose);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) =>
              Scaffold(body: PhoneBackupPendingLine(controller: controller)),
        ),
        GoRoute(
          path: AppRoutes.phoneBackupPending,
          builder: (_, _) => const Text('pending list'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));

    await tester.tap(banner);
    await tester.pumpAndSettle();

    expect(find.text('pending list'), findsOneWidget);
  });

  testWidgets('reads the library on mount when backup is enabled', (
    tester,
  ) async {
    setViewport(tester, wideViewport);
    final controller = PhoneBackupController(
      background: const _NoBackground(),
      openLedger: (_) async => InMemoryPhoneBackupLedger(),
      openSessions: (_) async => InMemoryUploadSessionStore(),
      loadSettings: (_) async => const PhoneBackupSettings(
        enabled: true,
        serial: '',
        phoneName: 'Pixel 8',
      ),
      access: ({bool request = false}) async => PhoneBackupAccess.full,
      listDevices: () async => const [],
      listAssets: () async => [
        for (final id in ['a', 'b'])
          PhoneBackupAsset(
            id: id,
            modified: DateTime(2024),
            created: DateTime(2024),
          ),
      ],
      isOnWifi: () async => false,
      account: () => (key: 'quark-ada', home: '/users/ada'),
      isSupported: () => true,
    );
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PhoneBackupPendingLine(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();

    expect(banner, findsOneWidget);
    expect(find.text('2 not on the Quark yet'), findsOneWidget);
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
