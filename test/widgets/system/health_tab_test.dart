import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/doctor_report.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/health_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/system/health_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

void main() {
  const sampleHealth = HealthStatus(
    healthy: true,
    alerts: [],
    cpuPercent: 12,
    cpuCorePercents: [10, 14],
    memPercent: 30,
    memUsedBytes: 1024,
    memTotalBytes: 4096,
    diskPercent: 25,
    diskUsedBytes: 2048,
    diskTotalBytes: 8192,
    temperatureCelsius: 42,
  );

  setUp(() async {
    await AppSettings.instance.addHost(
      HostEntry(name: 'Local', hostAddress: 'http://localhost:8080'),
    );
  });

  testWidgets('hides Features section without throwing on 404', (tester) async {
    setViewport(tester, const Size(800, 1200));

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: HealthTab(
            fetchHealth: () async => sampleHealth,
            fetchDoctor: ({bool refresh = false}) async {
              throw const ApiException(404, 'Not found');
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('System'), findsOneWidget);
    expect(find.byType(QuarkFeaturesSection), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('re-check calls fetchDoctor with refresh: true and updates UI', (
    tester,
  ) async {
    setViewport(tester, const Size(800, 1400));

    final calls = <bool>[];
    final initialReport = DoctorReport(
      checkedAt: DateTime.utc(2026, 8, 28, 22, 10),
      summary: const DoctorSummary(ok: 0, degraded: 0, unavailable: 1),
      features: const [
        DoctorFeature(
          id: 'backups.snapshots',
          name: 'Encrypted snapshot backups',
          description: 'Back up files.',
          status: DoctorStatus.unavailable,
          impact: 'Install restic first.',
          checks: ['bin.unknown_custom_id'],
        ),
      ],
      checks: const [
        DoctorCheck(
          id: 'bin.unknown_custom_id',
          name: 'restic',
          kind: 'binary',
          status: DoctorStatus.unavailable,
          detail: 'missing',
          fix: DoctorFix(
            summary: 'Install restic',
            command: 'sudo apt install restic',
          ),
        ),
      ],
    );
    final refreshedReport = DoctorReport(
      checkedAt: DateTime.utc(2026, 8, 28, 22, 11),
      summary: const DoctorSummary(ok: 1, degraded: 0, unavailable: 0),
      features: const [
        DoctorFeature(
          id: 'backups.snapshots',
          name: 'Encrypted snapshot backups',
          description: 'Back up files.',
          status: DoctorStatus.ok,
          impact: 'Install restic first.',
          checks: ['bin.unknown_custom_id'],
        ),
      ],
      checks: const [
        DoctorCheck(
          id: 'bin.unknown_custom_id',
          name: 'restic',
          kind: 'binary',
          status: DoctorStatus.ok,
          detail: 'found',
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: HealthTab(
            fetchHealth: () async => sampleHealth,
            fetchDoctor: ({bool refresh = false}) async {
              calls.add(refresh);
              return refresh ? refreshedReport : initialReport;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, [false]);
    expect(find.text('1 feature needs attention'), findsOneWidget);
    expect(find.text('sudo apt install restic'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('features_recheck_button')),
    );
    await tester.tap(find.byKey(const ValueKey('features_recheck_button')));
    await tester.pumpAndSettle();

    expect(calls, [false, true]);
    expect(find.text('All features available'), findsOneWidget);
    expect(find.text('1 working'), findsOneWidget);
  });
}
