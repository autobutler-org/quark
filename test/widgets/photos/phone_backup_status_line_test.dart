import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/widgets/photos/phone_backup_status_line.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// A controller that reports whatever the test hands it.
class _FixedController extends PhoneBackupController {
  _FixedController(this._status, {bool enabled = true})
    : _settings = PhoneBackupSettings(enabled: enabled),
      super(isSupported: () => true, account: () => null);

  final PhoneBackupStatus _status;
  final PhoneBackupSettings _settings;

  @override
  PhoneBackupStatus get status => _status;

  @override
  PhoneBackupSettings get settings => _settings;
}

/// The Photos status line for phone backup (#4162).
void main() {
  const narrowViewport = Size(360, 640);
  const wideViewport = Size(1280, 800);
  final line = find.byKey(const ValueKey('phone_backup_status_line'));

  Future<void> pumpLine(
    WidgetTester tester,
    Size size,
    PhoneBackupStatus status, {
    bool enabled = true,
  }) async {
    setViewport(tester, size);
    final controller = _FixedController(status, enabled: enabled);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              PhoneBackupStatusLine(controller: controller),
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

  testBothViewports('counts a run in progress', (tester, size) async {
    await pumpLine(
      tester,
      size,
      const PhoneBackupStatus(
        phase: PhoneBackupPhase.running,
        total: 3400,
        backedUp: 120,
      ),
    );

    expect(find.text('Backing up 120 of 3,400'), findsOneWidget);
  });

  testBothViewports('says a finished run backed everything up', (
    tester,
    size,
  ) async {
    await pumpLine(
      tester,
      size,
      PhoneBackupStatus(
        phase: PhoneBackupPhase.finished,
        total: 3400,
        backedUp: 3400,
        finishedAt: DateTime.now(),
      ),
    );

    expect(find.text('Backed up just now'), findsOneWidget);
  });

  testBothViewports('counts what could not be backed up', (tester, size) async {
    await pumpLine(
      tester,
      size,
      PhoneBackupStatus(
        phase: PhoneBackupPhase.finished,
        total: 3400,
        backedUp: 3385,
        failed: 3,
        waitingOnICloud: 12,
        finishedAt: DateTime.now(),
      ),
    );

    expect(
      find.text("3 couldn't be backed up · 12 waiting on iCloud"),
      findsOneWidget,
    );
  });

  testBothViewports('fits the longest line it can show', (tester, size) async {
    await pumpLine(
      tester,
      size,
      PhoneBackupStatus(
        phase: PhoneBackupPhase.interrupted,
        total: 1234567,
        finishedAt: DateTime.now(),
      ),
    );

    expect(line, findsOneWidget);
    expect(tester.getSize(line).width, lessThanOrEqualTo(size.width));
  });

  testBothViewports('takes no room before a run or with backup off', (
    tester,
    size,
  ) async {
    await pumpLine(tester, size, const PhoneBackupStatus());
    expect(line, findsNothing);

    await pumpLine(
      tester,
      size,
      const PhoneBackupStatus(phase: PhoneBackupPhase.running, total: 5),
      enabled: false,
    );
    expect(line, findsNothing);
  });

  testWidgets('a tap opens the Phone backup screen (#4166)', (tester) async {
    final controller = _FixedController(
      const PhoneBackupStatus(phase: PhoneBackupPhase.finished),
    );
    addTearDown(controller.dispose);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) =>
              Scaffold(body: PhoneBackupStatusLine(controller: controller)),
        ),
        GoRoute(
          path: AppRoutes.phoneBackup,
          builder: (_, _) => const Text('status screen'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));

    await tester.tap(line);
    await tester.pumpAndSettle();

    expect(find.text('status screen'), findsOneWidget);
  });

  test('words every phase', () {
    final at = DateTime(2026, 12, 2, 9);
    String? text(PhoneBackupPhase phase, {DateTime? now}) =>
        PhoneBackupText.statusLine(
          PhoneBackupStatus(phase: phase, finishedAt: at),
          now: now ?? at,
        );

    expect(text(PhoneBackupPhase.idle), isNull);
    expect(text(PhoneBackupPhase.running), 'Checking the photos on this phone');
    expect(
      text(PhoneBackupPhase.waitingForWifi),
      'Phone backup is waiting for Wi-Fi',
    );
    expect(text(PhoneBackupPhase.finished), 'Backed up just now');
    expect(
      text(PhoneBackupPhase.finished, now: at.add(const Duration(minutes: 5))),
      'Backed up 5 minutes ago',
    );
    expect(
      text(PhoneBackupPhase.finished, now: at.add(const Duration(hours: 1))),
      'Backed up 1 hour ago',
    );
    expect(PhoneBackupText.count(1234567), '1,234,567');
    expect(PhoneBackupText.count(999), '999');
    expect(
      PhoneBackupText.notification(
        const PhoneBackupStatus(
          phase: PhoneBackupPhase.running,
          total: 3400,
          backedUp: 120,
        ),
      ),
      'Backing up 120 of 3,400 to your Quark',
    );
  });
}
