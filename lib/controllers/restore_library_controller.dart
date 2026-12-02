import 'package:flutter/foundation.dart';
import 'package:quark/services/storage_service.dart';
import 'package:quark/utils/backup_run_label.dart';

/// Restores albums, favorites and account settings from a snapshot-backup
/// drive (#4214).
///
/// [restore] asks the Quark and keeps the outcome: [result] on success,
/// [error] when the restore was refused. [summary] is the sentence the Storage
/// tab shows for a success, naming the photos on a drive that is away and the
/// usernames the backup has that no account here matched. The page does not
/// build that sentence itself.
class RestoreLibraryController extends ChangeNotifier {
  /// Builds a controller. [restoreLibrary] defaults to
  /// [StorageService.restoreSnapshotLibrary].
  RestoreLibraryController({
    Future<LibraryRestoreResult> Function({
      required String deviceSerial,
      required String password,
      String? run,
    })?
    restoreLibrary,
  }) : _restoreLibrary =
           restoreLibrary ?? StorageService.restoreSnapshotLibrary;

  final Future<LibraryRestoreResult> Function({
    required String deviceSerial,
    required String password,
    String? run,
  })
  _restoreLibrary;

  LibraryRestoreResult? _result;
  Object? _error;

  /// The last successful restore, or null after a failure or before the first.
  LibraryRestoreResult? get result => _result;

  /// The thrown object from the last failed [restore]. A success clears it.
  Object? get error => _error;

  /// The sentence for [result], or null when there is none.
  String? get summary {
    final result = _result;
    return result == null ? null : restoreLibrarySummary(result);
  }

  /// Restores albums and favorites on [deviceSerial] from the backup [run],
  /// or the newest one when [run] is null. [password] is the admin's login
  /// password. Success sets [result] and clears [error]; a throw does the
  /// opposite.
  Future<void> restore({
    required String deviceSerial,
    required String password,
    String? run,
  }) async {
    try {
      _result = await _restoreLibrary(
        deviceSerial: deviceSerial,
        password: password,
        run: run,
      );
      _error = null;
    } catch (e) {
      _error = e;
      _result = null;
    }
    notifyListeners();
  }
}

/// The sentence for [result]: how many albums and favorites came back and
/// from which backup. When [LibraryRestoreResult.unattachedDriveItems] is not
/// zero it says how many photos wait for their drive, and when
/// [LibraryRestoreResult.unmatchedUsers] is not empty it names the usernames
/// no account here matched.
String restoreLibrarySummary(LibraryRestoreResult result) {
  final albums = result.albums == 1 ? '1 album' : '${result.albums} albums';
  final favorites = result.favorites == 1
      ? '1 favorite'
      : '${result.favorites} favorites';
  final run = result.run;
  final when = run == null ? '' : ', backed up ${backupRunLabel(run)}';
  final summary = StringBuffer('Restored $albums and $favorites$when.');
  final away = result.unattachedDriveItems;
  if (away > 0) {
    summary.write(
      away == 1
          ? ' 1 photo is on a drive that is not plugged in, and shows again '
                'once it is.'
          : ' $away photos are on a drive that is not plugged in, and show '
                'again once it is.',
    );
  }
  final names = result.unmatchedUsers;
  if (names.isNotEmpty) {
    summary.write(
      ' No account here matched these usernames, so their albums and '
      'favorites were left out: ${names.join(', ')}.',
    );
  }
  return summary.toString();
}
