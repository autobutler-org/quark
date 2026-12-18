import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/doctor_report.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/health_service.dart';
import 'package:quark/widgets/health/health_body.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #2011: the disk line has to say it is the whole disk, including system
/// software, the same scope the Files footer already names.
void main() {
  const healthyStatus = HealthStatus(
    healthy: true,
    alerts: [],
    cpuPercent: 10,
    cpuCorePercents: [],
    memPercent: 20,
    memUsedBytes: 0,
    memTotalBytes: 0,
    diskPercent: 12.5,
    diskUsedBytes: 16 * 1024 * 1024 * 1024,
    diskTotalBytes: 128 * 1024 * 1024 * 1024,
    temperatureCelsius: 0,
  );

  testWidgets('the disk card names the whole disk, not a percent change', (
    tester,
  ) async {
    setViewport(tester, const Size(800, 1200));

    await AppSettings.instance.addHost(
      HostEntry(name: 'Local', hostAddress: 'http://localhost:8080'),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: HealthBody(
            status: healthyStatus,
            error: null,
            isInitialLoad: false,
            onRetry: _noop,
            onManageHosts: _noop,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Disk'), findsOneWidget);
    expect(find.text('12.5%'), findsOneWidget);
    expect(
      find.text(
        '16.0 GB used of 128.0 GB · whole disk, including system software',
      ),
      findsOneWidget,
    );
    expect(find.text('0 B used of 0 B'), findsOneWidget);
    // Without a doctorReport (e.g. 404 on older backend), Features stays hidden.
    expect(find.byType(QuarkFeaturesSection), findsNothing);
  });

  testWidgets('renders Features section including unknown check IDs', (
    tester,
  ) async {
    setViewport(tester, const Size(800, 1200));

    await AppSettings.instance.addHost(
      HostEntry(name: 'Local', hostAddress: 'http://localhost:8080'),
    );

    final report = DoctorReport(
      checkedAt: DateTime.utc(2026, 8, 28, 22, 10),
      summary: const DoctorSummary(ok: 1, degraded: 0, unavailable: 1),
      features: const [
        DoctorFeature(
          id: 'video.thumbnails',
          name: 'Video thumbnails',
          description: 'Preview images for videos.',
          status: DoctorStatus.ok,
          impact: 'Videos show a placeholder.',
          checks: [],
        ),
        DoctorFeature(
          id: 'future.feature',
          name: 'Future capability',
          description: 'A newer server capability.',
          status: DoctorStatus.unavailable,
          impact: 'Install the future package to enable this.',
          checks: ['bin.unknown_future_check'],
        ),
      ],
      checks: const [
        DoctorCheck(
          id: 'bin.unknown_future_check',
          name: 'future-pkg',
          kind: 'binary',
          status: DoctorStatus.unavailable,
          detail: 'not found on PATH',
          fix: DoctorFix(
            summary: 'Install future-pkg',
            command: 'sudo apt install future-pkg',
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: HealthBody(
            status: healthyStatus,
            error: null,
            isInitialLoad: false,
            onRetry: _noop,
            onManageHosts: _noop,
            doctorReport: report,
            onRecheckFeatures: _noop,
            onToggleWorkingFeatures: _noop,
            onCopyFixCommand: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(QuarkFeaturesSection), findsOneWidget);
    expect(find.text('Future capability'), findsOneWidget);
    expect(find.text('sudo apt install future-pkg'), findsOneWidget);
    expect(find.text('1 working'), findsOneWidget);
  });
}

void _noop() {}
