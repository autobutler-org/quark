import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/restore_library_controller.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/backup_run_label.dart';
import 'package:quark/utils/error_text.dart';

/// The sentence the Storage tab shows after an albums and favorites restore,
/// and the refusals the Quark answers with (#4214).
void main() {
  test('reports the counts and the backup, and sends the run', () async {
    final calls = <(String, String, String?)>[];
    final controller = RestoreLibraryController(
      restoreLibrary:
          ({
            required String deviceSerial,
            required String password,
            String? run,
          }) async {
            calls.add((deviceSerial, password, run));
            return const LibraryRestoreResult(
              albums: 3,
              favorites: 12,
              run: '2026-11-02 09.00',
            );
          },
    );
    addTearDown(controller.dispose);

    await controller.restore(
      deviceSerial: 'USB2',
      password: 'secret',
      run: '2026-11-02 09.00',
    );

    expect(calls, [('USB2', 'secret', '2026-11-02 09.00')]);
    expect(controller.error, isNull);
    expect(controller.result?.albums, 3);
    expect(
      controller.summary,
      'Restored 3 albums and 12 favorites, backed up '
      '${backupRunLabel('2026-11-02 09.00')}.',
    );
  });

  test('says how many photos wait for a drive that is away', () {
    expect(
      restoreLibrarySummary(
        const LibraryRestoreResult(
          albums: 1,
          favorites: 1,
          unattachedDriveItems: 1,
        ),
      ),
      'Restored 1 album and 1 favorite. 1 photo is on a drive that is not '
      'plugged in, and shows again once it is.',
    );
    expect(
      restoreLibrarySummary(
        const LibraryRestoreResult(albums: 2, unattachedDriveItems: 4),
      ),
      'Restored 2 albums and 0 favorites. 4 photos are on a drive that is '
      'not plugged in, and show again once it is.',
    );
  });

  test('names the usernames no account matched', () async {
    final controller = RestoreLibraryController(
      restoreLibrary:
          ({
            required String deviceSerial,
            required String password,
            String? run,
          }) async => const LibraryRestoreResult(
            albums: 1,
            favorites: 1,
            unmatchedUsers: ['carol', 'dave'],
          ),
    );
    addTearDown(controller.dispose);

    await controller.restore(deviceSerial: 'USB2', password: 'secret');

    expect(
      controller.summary,
      'Restored 1 album and 1 favorite. No account here matched these '
      'usernames, so their albums and favorites were left out: carol, dave.',
    );
  });

  test('a library that is not empty is that sentence', () async {
    final controller = _refusing(
      const MessageException('an account already has albums or favorites'),
    );

    await controller.restore(deviceSerial: 'USB2', password: 'secret');

    expect(controller.result, isNull);
    expect(controller.summary, isNull);
    expect(
      Errors.message(controller.error, 'restore albums and favorites'),
      'An account already has albums or favorites.',
    );
  });
}

RestoreLibraryController _refusing(Object error) {
  final controller = RestoreLibraryController(
    restoreLibrary:
        ({
          required String deviceSerial,
          required String password,
          String? run,
        }) => Future<LibraryRestoreResult>.error(error),
  );
  addTearDown(controller.dispose);
  return controller;
}
