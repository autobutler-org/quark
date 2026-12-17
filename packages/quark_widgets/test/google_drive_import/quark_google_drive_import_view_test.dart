import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const sampleDrives = [
    GoogleDriveDestinationDrive(
      serial: '',
      name: 'Internal drive',
      isInternal: true,
      freeBytes: 64 * 1024 * 1024 * 1024,
    ),
    GoogleDriveDestinationDrive(
      serial: 'USB-1234',
      name: 'Media USB',
      isInternal: false,
      freeBytes: 512 * 1024 * 1024 * 1024,
    ),
  ];

  testBothViewports('renders start screen, limits, and drive selector', (
    tester,
    size,
  ) async {
    String? pickedSerial;
    await pumpAt(
      tester,
      QuarkGoogleDriveImportView(
        isLoading: false,
        isSubmitting: false,
        relayConfigured: false,
        drives: sampleDrives,
        selectedDriveSerial: '',
        jobs: const [],
        onSelectDrive: (s) => pickedSerial = s,
        onStartRelayAuth: () {},
        onStartDesktopAuth: (_, _) {},
        onOpenAuthUrl: (_) {},
        onCompleteRelayImport: () {},
        onCompleteDesktopImport: (_) {},
        onResetAuth: () {},
        onResumeJob: (_) {},
        onCancelJob: (_) {},
        onOpenDestinationFolder: (_, _) {},
        onOpenReportFile: (_, _) {},
      ),
      size: size,
    );

    expect(find.text('One-time snapshot, not sync'), findsOneWidget);
    expect(find.text('Access is revoked automatically'), findsOneWidget);
    expect(find.text('Workspace conversion limits'), findsOneWidget);
    expect(
      find.text('Google Photos camera roll stays on Takeout'),
      findsOneWidget,
    );
    expect(find.text('Internal drive'), findsOneWidget);
    expect(find.text('Media USB'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_drive_USB-1234')),
    );
    await tester.tap(find.byKey(const ValueKey('gdrive_drive_USB-1234')));
    await tester.pump();
    expect(pickedSerial, 'USB-1234');
    await expectTapTargetGuidelines(tester);
  });

  testWidgets('desktop OAuth flow emits client credentials and pasted code', (
    tester,
  ) async {
    String? sentClientId;
    String? sentSecret;
    String? openedUrl;
    String? pastedCode;

    await pumpAt(
      tester,
      QuarkGoogleDriveImportView(
        isLoading: false,
        isSubmitting: false,
        relayConfigured: false,
        drives: sampleDrives,
        selectedDriveSerial: '',
        jobs: const [],
        onSelectDrive: (_) {},
        onStartRelayAuth: () {},
        onStartDesktopAuth: (id, secret) {
          sentClientId = id;
          sentSecret = secret;
        },
        onOpenAuthUrl: (_) {},
        onCompleteRelayImport: () {},
        onCompleteDesktopImport: (_) {},
        onResetAuth: () {},
        onResumeJob: (_) {},
        onCancelJob: (_) {},
        onOpenDestinationFolder: (_, _) {},
        onOpenReportFile: (_, _) {},
      ),
    );

    await tester.enterText(
      find.byKey(const ValueKey('gdrive_client_id_field')),
      'desktop-client-id',
    );
    await tester.enterText(
      find.byKey(const ValueKey('gdrive_client_secret_field')),
      'desktop-secret',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_start_desktop_auth')),
    );
    await tester.tap(find.byKey(const ValueKey('gdrive_start_desktop_auth')));
    await tester.pump();

    expect(sentClientId, 'desktop-client-id');
    expect(sentSecret, 'desktop-secret');

    // Render step 2 with active PKCE session.
    await pumpAt(
      tester,
      QuarkGoogleDriveImportView(
        isLoading: false,
        isSubmitting: false,
        relayConfigured: false,
        drives: sampleDrives,
        selectedDriveSerial: '',
        authSession: const GoogleDriveAuthSession(
          state: 'st-1',
          authUrl: 'https://accounts.google.com/o/oauth2/v2/auth?state=st-1',
          redirectUri: 'http://127.0.0.1',
          mode: 'desktop',
        ),
        jobs: const [],
        onSelectDrive: (_) {},
        onStartRelayAuth: () {},
        onStartDesktopAuth: (_, _) {},
        onOpenAuthUrl: (u) => openedUrl = u,
        onCompleteRelayImport: () {},
        onCompleteDesktopImport: (c) => pastedCode = c,
        onResetAuth: () {},
        onResumeJob: (_) {},
        onCancelJob: (_) {},
        onOpenDestinationFolder: (_, _) {},
        onOpenReportFile: (_, _) {},
      ),
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_open_auth_url')),
    );
    await tester.tap(find.byKey(const ValueKey('gdrive_open_auth_url')));
    await tester.pump();
    expect(openedUrl, contains('state=st-1'));

    await tester.enterText(
      find.byKey(const ValueKey('gdrive_code_field')),
      'http://127.0.0.1/?state=st-1&code=abc123',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_complete_desktop_import')),
    );
    await tester.tap(
      find.byKey(const ValueKey('gdrive_complete_desktop_import')),
    );
    await tester.pump();
    expect(pastedCode, 'http://127.0.0.1/?state=st-1&code=abc123');
  });

  testBothViewports('renders listing, disk-full pause/resume, and completion', (
    tester,
    size,
  ) async {
    int? resumedId;
    int? canceledId;
    String? openedFolder;
    String? openedReport;

    await pumpAt(
      tester,
      QuarkGoogleDriveImportView(
        isLoading: false,
        isSubmitting: false,
        relayConfigured: true,
        drives: sampleDrives,
        selectedDriveSerial: '',
        jobs: const [
          GoogleDriveImportJob(
            id: 1,
            name: 'Import Google Drive 2026-12-17',
            status: 'running',
            progress: 0,
            phase: GoogleDriveImportPhase.listing,
            destinationSerial: '',
            destinationPath: 'Google Drive 2026-12-17',
            hasToken: true,
          ),
          GoogleDriveImportJob(
            id: 2,
            name: 'Import Google Drive 2026-12-16',
            status: 'failed',
            progress: 0.4,
            phase: GoogleDriveImportPhase.pausedDiskFull,
            destinationSerial: 'USB-1234',
            destinationPath: 'Google Drive 2026-12-16',
            totalFiles: 100,
            completedFiles: 40,
            bytesWritten: 2048000,
            hasToken: true,
          ),
          GoogleDriveImportJob(
            id: 3,
            name: 'Import Google Drive 2026-12-15',
            status: 'completed',
            progress: 1.0,
            phase: GoogleDriveImportPhase.completed,
            destinationSerial: '',
            destinationPath: 'Google Drive 2026-12-15',
            reportPath: 'Google Drive 2026-12-15/Import report.txt',
            totalFiles: 50,
            completedFiles: 50,
            exportedFiles: 10,
            bytesWritten: 5000000,
          ),
        ],
        onSelectDrive: (_) {},
        onStartRelayAuth: () {},
        onStartDesktopAuth: (_, _) {},
        onOpenAuthUrl: (_) {},
        onCompleteRelayImport: () {},
        onCompleteDesktopImport: (_) {},
        onResetAuth: () {},
        onResumeJob: (id) => resumedId = id,
        onCancelJob: (id) => canceledId = id,
        onOpenDestinationFolder: (serial, path) =>
            openedFolder = '$serial:$path',
        onOpenReportFile: (serial, path) => openedReport = '$serial:$path',
      ),
      size: size,
    );

    expect(find.text('Listing My Drive files'), findsOneWidget);
    expect(find.text('Paused — destination drive is full'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_resume_job_2')),
    );
    await tester.tap(find.byKey(const ValueKey('gdrive_resume_job_2')));
    await tester.pump();
    expect(resumedId, 2);

    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_cancel_job_1')),
    );
    await tester.tap(find.byKey(const ValueKey('gdrive_cancel_job_1')));
    await tester.pump();
    expect(canceledId, 1);

    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_open_folder_3')),
    );
    await tester.tap(find.byKey(const ValueKey('gdrive_open_folder_3')));
    await tester.pump();
    expect(openedFolder, ':Google Drive 2026-12-15');

    await tester.ensureVisible(
      find.byKey(const ValueKey('gdrive_open_report_3')),
    );
    await tester.tap(find.byKey(const ValueKey('gdrive_open_report_3')));
    await tester.pump();
    expect(openedReport, ':Google Drive 2026-12-15/Import report.txt');
  });
}
