import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/google_drive_import_controller.dart';
import 'package:quark/services/google_drive_import_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const drives = [
    GoogleDriveDestinationDrive(
      serial: '',
      name: 'Internal drive',
      isInternal: true,
      freeBytes: 50 * 1024 * 1024 * 1024,
    ),
    GoogleDriveDestinationDrive(
      serial: 'USB-99',
      name: 'Backup USB',
      isInternal: false,
      freeBytes: 500 * 1024 * 1024 * 1024,
    ),
  ];

  test(
    'loads config, runs desktop auth, starts import, and resumes/cancels',
    () async {
      var currentJobs = <GoogleDriveImportJob>[];
      String? startedSerial;
      String? startedCode;
      int? resumedId;
      int? canceledId;

      final controller = GoogleDriveImportController(
        fetchConfig: () async => const GoogleDriveImportConfig(
          relayConfigured: false,
          drives: drives,
        ),
        listImports: () async => currentJobs,
        startAuth:
            ({
              required String mode,
              String clientId = '',
              String clientSecret = '',
              String redirectUri = '',
            }) async => GoogleDriveAuthSession(
              state: 'state-1',
              authUrl:
                  'https://accounts.google.com/o/oauth2/v2/auth?state=state-1',
              redirectUri: 'http://127.0.0.1',
              mode: mode,
            ),
        startImport:
            ({
              required String deviceSerial,
              required String state,
              String codeOrRedirectUrl = '',
              bool useRelay = false,
            }) async {
              startedSerial = deviceSerial;
              startedCode = codeOrRedirectUrl;
              currentJobs = const [
                GoogleDriveImportJob(
                  id: 7,
                  name: 'Import Google Drive 2026-12-17',
                  status: 'failed',
                  progress: 0.5,
                  phase: GoogleDriveImportPhase.pausedDiskFull,
                  destinationSerial: 'USB-99',
                  destinationPath: 'Google Drive 2026-12-17',
                  hasToken: true,
                ),
              ];
              return const QueuedGoogleDriveImport(
                jobId: 7,
                deviceSerial: 'USB-99',
                relPath: 'Google Drive 2026-12-17',
              );
            },
        resumeImport: (id) async {
          resumedId = id;
          return currentJobs.first;
        },
        cancelImport: (id) async {
          canceledId = id;
          currentJobs = const [
            GoogleDriveImportJob(
              id: 7,
              name: 'Import Google Drive 2026-12-17',
              status: 'canceled',
              progress: 0.5,
              phase: GoogleDriveImportPhase.canceled,
              destinationSerial: 'USB-99',
              destinationPath: 'Google Drive 2026-12-17',
            ),
          ];
          return currentJobs.first;
        },
        pollInterval: const Duration(hours: 1),
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      expect(controller.isLoading, isFalse);
      expect(controller.drives, hasLength(2));
      expect(controller.selectedDriveSerial, '');

      controller.selectDrive('USB-99');
      expect(controller.selectedDriveSerial, 'USB-99');

      final session = await controller.startDesktopAuth('cid', 'client-secret');
      expect(session?.state, 'state-1');
      expect(controller.authSession?.state, 'state-1');

      final ok = await controller.completeDesktopImport(
        'http://127.0.0.1/?state=state-1&code=xyz',
      );
      expect(ok, isTrue);
      expect(startedSerial, 'USB-99');
      expect(startedCode, 'http://127.0.0.1/?state=state-1&code=xyz');
      expect(controller.authSession, isNull);
      expect(controller.jobs, hasLength(1));

      await controller.resumeJob(7);
      expect(resumedId, 7);

      await controller.cancelJob(7);
      expect(canceledId, 7);
      expect(controller.jobs.first.phase, GoogleDriveImportPhase.canceled);
    },
  );

  test(
    'surfaces policy_enforced server message through Errors.message',
    () async {
      final controller = GoogleDriveImportController(
        fetchConfig: () async => const GoogleDriveImportConfig(
          relayConfigured: true,
          drives: drives,
        ),
        listImports: () async => const [],
        startAuth:
            ({
              required String mode,
              String clientId = '',
              String clientSecret = '',
              String redirectUri = '',
            }) async => const GoogleDriveAuthSession(
              state: 'st-2',
              authUrl:
                  'https://accounts.google.com/o/oauth2/v2/auth?state=st-2',
              redirectUri: 'https://relay.example/callback',
              mode: 'relay',
            ),
        startImport:
            ({
              required String deviceSerial,
              required String state,
              String codeOrRedirectUrl = '',
              bool useRelay = false,
            }) async {
              throw const MessageException(
                'this Google account is enrolled in Google Advanced Protection '
                '(policy_enforced); use Google Takeout import (#904) instead',
              );
            },
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      await controller.startRelayAuth();
      final ok = await controller.completeRelayImport();
      expect(ok, isFalse);
      expect(controller.error, contains('Advanced Protection'));
      expect(controller.error, contains('Takeout'));
    },
  );
}
