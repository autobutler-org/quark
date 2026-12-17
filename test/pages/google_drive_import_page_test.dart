import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/google_drive_import_controller.dart';
import 'package:quark/pages/google_drive_import_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/google_drive_import_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  testWidgets('navigates to destination folder and report file on completion', (
    tester,
  ) async {
    String? navigatedTo;
    final controller = GoogleDriveImportController(
      fetchConfig: () async => const GoogleDriveImportConfig(
        relayConfigured: false,
        drives: [
          GoogleDriveDestinationDrive(
            serial: '',
            name: 'Internal drive',
            isInternal: true,
            freeBytes: 64 * 1024 * 1024 * 1024,
          ),
        ],
      ),
      listImports: () async => const [
        GoogleDriveImportJob(
          id: 9,
          name: 'Import Google Drive 2026-12-17',
          status: 'completed',
          progress: 1.0,
          phase: GoogleDriveImportPhase.completed,
          destinationSerial: '',
          destinationPath: 'Google Drive 2026-12-17',
          reportPath: 'Google Drive 2026-12-17/Import report.txt',
          totalFiles: 12,
          completedFiles: 12,
          exportedFiles: 4,
          bytesWritten: 2048,
        ),
      ],
    );
    addTearDown(controller.dispose);

    final router = GoRouter(
      initialLocation: AppRoutes.googleDriveImport,
      routes: [
        GoRoute(
          path: AppRoutes.googleDriveImport,
          builder: (context, state) =>
              GoogleDriveImportPage(controller: controller),
        ),
        GoRoute(
          path: '/files/:path(.*)',
          builder: (context, state) {
            navigatedTo = state.uri.toString();
            return const Scaffold(body: Text('Files destination'));
          },
        ),
        GoRoute(
          path: '/view/:path(.*)',
          builder: (context, state) {
            navigatedTo = state.uri.toString();
            return const Scaffold(body: Text('Report viewer'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Import from Google Drive'), findsOneWidget);
    expect(find.text('Google Drive 2026-12-17'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_open_report_9')),
    );
    await tester.tap(find.byKey(const ValueKey('gdrive_open_report_9')));
    await tester.pumpAndSettle();

    expect(find.text('Report viewer'), findsOneWidget);
    expect(
      navigatedTo,
      AppRoutes.viewFilePath('Google Drive 2026-12-17/Import report.txt'),
    );
  });
}
