import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/drive_restore_controller.dart';
import 'package:quark/models/drive_restore.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/setup/drive_restore_offer.dart';

/// The setup page's offer (#5393): a backup drive plugged in while the page
/// is open shows up, and the offer opens the wizard for that drive.
void main() {
  final settings = AppSettings.instance;

  setUp(() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    await settings.addHost(
      HostEntry(name: 'Home', hostAddress: 'http://localhost:8095'),
    );
  });

  tearDown(() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
  });

  testWidgets('shows nothing, then the drive once it is plugged in', (
    tester,
  ) async {
    var drives = const <DriveRestoreDrive>[];
    final controller = DriveRestoreController(listDrives: () async => drives);
    addTearDown(controller.dispose);
    final router = GoRouter(
      initialLocation: AppRoutes.setup,
      routes: [
        GoRoute(
          path: AppRoutes.setup,
          builder: (context, state) =>
              Scaffold(body: DriveRestoreOffer(controller: controller)),
        ),
        GoRoute(
          path: AppRoutes.driveRestore,
          builder: (context, state) =>
              Text('wizard for ${state.uri.queryParameters['drive']}'),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pump();

    expect(find.text('We found a backup drive'), findsNothing);

    drives = [
      DriveRestoreDrive(
        serial: 'USB1',
        name: 'Backup A',
        kind: DriveRestoreDriveKind.restorable,
        lastBackupAt: DateTime(2026, 11, 2, 9),
      ),
    ];
    await tester.pump(DriveRestoreOffer.pollInterval);
    await tester.pump();

    expect(find.text('We found a backup drive'), findsOneWidget);
    expect(find.textContaining('last backed up Nov 2, 2026'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('drive_restore_found_restore')));
    await tester.pumpAndSettle();

    expect(find.text('wizard for USB1'), findsOneWidget);
  });
}
