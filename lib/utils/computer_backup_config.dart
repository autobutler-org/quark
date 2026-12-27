import 'dart:math' as math;

import 'package:quark/models/computer_backup.dart';
import 'package:quark/models/computer_backup_report.dart';
import 'package:quark/services/storage_service.dart' show StorageDevice;
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark_widgets/quark_widgets.dart' show ComputerBackupQuestion;

/// Tuning for folder backup from a computer (#5574), as
/// `docs/design/computer-backup.md` settles it.
abstract final class ComputerBackupConfig {
  /// The folder in the account's home that every computer's backup sits
  /// under.
  static const String folderName = 'Computer backup';

  /// How many files go to the Quark at once.
  static const int maxConcurrentUploads = 2;

  /// The most files one computer backs up. Each is a row in the Quark's file
  /// index and an entry in this app's memory.
  static const int maxFiles = 100000;

  /// The largest file that is backed up. Anything bigger is mostly
  /// installers and virtual machines.
  static const int maxFileBytes = 4 * 1024 * 1024 * 1024;

  /// The free space a run leaves on the Quark's drive, unless a tenth of the
  /// drive is less.
  static const int reserveBytes = 10 * 1024 * 1024 * 1024;

  /// How many bytes a run sends before it asks the Quark for its free space
  /// again, since others fill the drive too.
  static const int freeSpaceCheckBytes = 512 * 1024 * 1024;

  /// How many skipped files are kept by name. The rest are only counted.
  static const int maxListedSkips = 200;

  /// How many files in a row may fail to reach the Quark before the run
  /// stops and leaves the rest for the next one.
  static const int maxConsecutiveUnreachable = 3;

  /// The longest name a computer can be given.
  static const int maxNameLength = 60;

  /// How long a file has to be left alone before it is sent by itself.
  static const Duration quietTime = Duration(seconds: 30);

  /// The least time between two sends of one file, when nobody asks.
  static const Duration resendInterval = Duration(minutes: 10);

  /// The largest copy the Quark keeps as an earlier version. Beyond it, and on
  /// a USB drive, the old copy and the new one both stay.
  static const int maxVersionedBytes = 256 * 1024 * 1024;

  /// The least time between two separate copies of one file.
  static const Duration separateCopyInterval = Duration(days: 1);

  /// How many separate copies of one file are sent before the person has to
  /// ask for more.
  static const int maxSeparateCopies = 3;

  /// How often every folder is read again, since watching misses changes.
  static const Duration scanInterval = Duration(hours: 6);

  /// The same once the system allows no more watched folders.
  static const Duration unwatchedScanInterval = Duration(minutes: 15);

  /// How long a run that could not go on waits before it tries again, unless
  /// the Quark comes back in reach sooner.
  static const Duration retryInterval = Duration(minutes: 15);

  /// How long backup may go without finishing before it says so. The Quark
  /// says so after as long for the account's other devices.
  static const Duration stalledAfter = Duration(days: 7);

  /// How often the Quark is told where the backup stands while nothing about
  /// it changes (#5579). It calls a computer offline after 24 hours.
  static const Duration reportInterval = Duration(hours: 1);

  /// How many changes may be waiting before reading every folder is the
  /// lesser work.
  static const int maxQueuedChanges = 5000;

  /// How long changes are gathered before they are handed over.
  static const Duration watchBatchInterval = Duration(seconds: 1);

  /// How often a folder that is missing is looked for, such as one on a
  /// drive that is not plugged in.
  static const Duration missingFolderInterval = Duration(minutes: 1);

  /// Backup waits while the battery is below this many percent and not
  /// charging.
  static const int lowBatteryPercent = 20;

  /// How many files, and how many bytes of them, are read before the Quark is
  /// asked whether it already has them.
  static const int maxHashedAhead = 100;

  /// See [maxHashedAhead].
  static const int maxHashedAheadBytes = 64 * 1024 * 1024;

  /// The free space, in bytes, a run leaves on a drive of [totalBytes].
  static int reserveFor(int totalBytes) =>
      math.min(reserveBytes, totalBytes ~/ 10);
}

/// Every sentence folder backup shows that is not an error (#5574). Error
/// copy stays in `Errors`.
abstract final class ComputerBackupText {
  /// The section's title.
  static const String title = 'Back up folders from this computer';

  /// What the storage device row says for built-in storage.
  static const String builtInStorage = PhoneBackupText.builtInStorage;

  /// The title and body asking before backup is turned off.
  static const String turnOffTitle = 'Stop backing up this computer?';

  /// What turning backup off does, under [turnOffTitle].
  static const String turnOffBody =
      'New files will no longer be copied to your Quark. Everything already '
      'copied stays on your Quark, and nothing on this computer changes.';

  /// The title asking before the folder [name] is removed.
  static String removeTitle(String name) => 'Stop backing up $name?';

  /// What removing a folder does, under [removeTitle].
  static const String removeBody =
      'New files in this folder will no longer be copied. Everything already '
      'copied stays on your Quark, and nothing on this computer changes.';

  /// What the backup is doing or waiting for, in one sentence. Empty when it
  /// is doing nothing: how it stands is then the summary's to say.
  static String status(ComputerBackupStatus status) {
    return switch (status.phase) {
      ComputerBackupPhase.counting => 'Looking through your folders…',
      ComputerBackupPhase.running =>
        'Backing up. ${count(status.backedUp)} of '
            '${files(status.total)} done.',
      ComputerBackupPhase.stopped =>
        'Stopped. Choose Back up now to carry on where it left off.',
      ComputerBackupPhase.interrupted =>
        "Couldn't reach your Quark. The backup carries on by itself once it "
            'can.',
      ComputerBackupPhase.waitingForNetwork =>
        "Waiting for a network that isn't metered, such as your Wi-Fi at "
            'home. To copy now anyway, choose Back up now.',
      ComputerBackupPhase.waitingForPower =>
        'Waiting until this computer is charged and no longer saving power. '
            'To copy now anyway, choose Back up now.',
      ComputerBackupPhase.quarkFull =>
        'Your Quark is almost full, so the backup stopped. Make some room on '
            'it, then choose Back up now.',
      ComputerBackupPhase.needsDevice =>
        'The drive this backup goes to is not connected to your Quark. Plug '
            'it in, or choose another drive.',
      ComputerBackupPhase.idle ||
      ComputerBackupPhase.finished ||
      ComputerBackupPhase.confirmCopy ||
      ComputerBackupPhase.confirmMetered ||
      ComputerBackupPhase.nameTaken ||
      ComputerBackupPhase.copyMissing => '',
    };
  }

  /// What a first copy would take: "12,400 files, 38 GB. Your Quark has
  /// 410 GB free."
  static String estimate(ComputerBackupEstimate estimate) => [
    '${files(estimate.files)}, ${StorageDevice.formatBytes(estimate.bytes)}.',
    if (estimate.freeBytes case final free?)
      'Your Quark has ${StorageDevice.formatBytes(free)} free.',
    if (!estimate.fits)
      'That is more than it has room for, so the backup will stop when your '
          'Quark is almost full.',
  ].join(' ');

  /// Asked when the person wants to back up on a metered network.
  static const String metered =
      'This network may charge for what you send, as a phone sharing its '
      'connection does. Do you want to back up now anyway?';

  /// Asked when the Quark already has a folder with this computer's name.
  static String nameTaken(String name) =>
      'Your Quark already has a backup from a computer called "$name". If it '
      'was this computer, you can carry on with it. If it was another one, '
      'give this computer a different name.';

  /// Asked when the computer's whole folder is gone from the Quark.
  static String copyMissing(String name) =>
      'The backup of "$name" is no longer on your Quark. Do you want to back '
      'everything up again?';

  /// What [status] is waiting to be told about the computer called [name],
  /// null when it is not waiting.
  static ComputerBackupQuestion? question(
    ComputerBackupStatus status,
    String name,
  ) => switch (status) {
    ComputerBackupStatus(
      phase: ComputerBackupPhase.confirmCopy,
      estimate: final estimate?,
    ) =>
      ComputerBackupQuestion(
        message: ComputerBackupText.estimate(estimate),
        acceptLabel: 'Start copying',
        declineLabel: 'Not now',
      ),
    ComputerBackupStatus(phase: ComputerBackupPhase.confirmMetered) =>
      const ComputerBackupQuestion(
        message: metered,
        acceptLabel: 'Back up anyway',
        declineLabel: 'Not now',
      ),
    ComputerBackupStatus(phase: ComputerBackupPhase.nameTaken) =>
      ComputerBackupQuestion(
        message: nameTaken(name),
        acceptLabel: 'Use this folder',
        declineLabel: 'Choose another name',
      ),
    ComputerBackupStatus(phase: ComputerBackupPhase.copyMissing) =>
      ComputerBackupQuestion(
        message: copyMissing(name),
        acceptLabel: 'Back up again',
        declineLabel: 'Not now',
      ),
    _ => null,
  };

  /// What a folder's row says when it was not read in the last run, null
  /// when it was. [leftOut] files were over [ComputerBackupConfig.maxFiles].
  static String? folderNote(ComputerFolderState state, {int leftOut = 0}) =>
      switch (state) {
        ComputerFolderState.missing =>
          "This folder can't be found. If it is on a drive, plug the drive "
              'in. The copies on your Quark are safe.',
        ComputerFolderState.unreadable =>
          "Quark isn't allowed to open this folder. The copies on your Quark "
              'are safe.',
        ComputerFolderState.read when leftOut > 0 =>
          '${files(leftOut)} left out. Quark backs up at most '
              '${count(ComputerBackupConfig.maxFiles)} files from one '
              'computer.',
        ComputerFolderState.read => null,
      };

  /// What was left out of the backup, one sentence per reason in [counts],
  /// which are keyed as [ComputerBackupReport.skipped] is.
  static List<String> skipped(Map<String, int> counts) => [
    for (final MapEntry(key: reason, value: n) in counts.entries)
      if (n > 0)
        switch (reason) {
          ComputerBackupSkipReason.toolFolders =>
            '${_n(n, 'folder', 'folders')} of files that apps can make again '
                'skipped.',
          ComputerBackupSkipReason.links =>
            '${_n(n, 'shortcut', 'shortcuts')} to other places skipped.',
          ComputerBackupSkipReason.emptyFiles =>
            '${_n(n, 'empty file', 'empty files')} skipped.',
          ComputerBackupSkipReason.networkDrives =>
            '${_n(n, 'network drive', 'network drives')} skipped.',
          ComputerBackupSkipReason.tooLarge =>
            '${files(n)} too large to back up.',
          ComputerBackupSkipReason.unreadable =>
            "${files(n)} Quark couldn't open.",
          ComputerBackupSkipReason.cloudOnly =>
            '${files(n)} only in the cloud, not on the computer.',
          ComputerBackupSkipReason.changesTooOften =>
            '${files(n)} changing too often to keep backing up.',
          ComputerBackupSkipReason.overLimit =>
            '${files(n)} left out. Quark backs up at most '
                '${count(ComputerBackupConfig.maxFiles)} files from one '
                'computer.',
          _ => '${files(n)} left out.',
        },
  ];

  /// How many of [counts] the person may expect to be backed up: everything
  /// but what apps make again, shortcuts, empty files and network drives.
  static int unexpectedlySkipped(Map<String, int> counts) => [
    for (final MapEntry(key: reason, value: n) in counts.entries)
      if (!const {
        ComputerBackupSkipReason.toolFolders,
        ComputerBackupSkipReason.links,
        ComputerBackupSkipReason.emptyFiles,
        ComputerBackupSkipReason.networkDrives,
      }.contains(reason))
        n,
  ].fold(0, (sum, n) => sum + n);

  /// The files that changed too recently to be sent yet.
  static String waiting(int n) =>
      '${files(n)} changed a short while ago and will be copied by '
      '${n == 1 ? 'itself' : 'themselves'}.';

  /// [n] files were backed up and then deleted on the Quark.
  static String deletedOnQuark(int n) =>
      '${files(n)} deleted on your Quark. '
      '${n == 1 ? "It isn't" : "They aren't"} copied again unless '
      '${n == 1 ? 'it changes' : 'they change'}.';

  /// The notice that Quark goes on with its window closed (#5578).
  static const String runningTitle = 'Quark is still backing up';

  /// See [runningTitle].
  static const String runningBody =
      'The window is closed, but new and changed files in your folders are '
      'still copied to your Quark. To stop that, choose Quit Quark.';

  /// The notice's button that shows the window again.
  static const String open = 'Open Quark';

  /// The button that ends Quark, on the notice and in Settings.
  static const String quit = 'Quit Quark';

  /// The title of the list of files deleted on the Quark.
  static const String deletedTitle = 'Deleted on your Quark';

  /// The reason each file in that list gives.
  static const String deletedReason =
      'Its copy was deleted on your Quark. The file on this computer is still '
      'here.';

  /// The title over the account's computers on a device that is not one of
  /// them, and on one that is.
  static const String computersTitle = 'Computers that back up folders';

  /// See [computersTitle].
  static const String otherComputersTitle = 'Your other computers';

  /// The title asking before the computer [name] is taken off the list.
  static String forgetTitle(String name) => 'Remove $name from the list?';

  /// What taking a computer off the list does, under [forgetTitle].
  static const String forgetBody =
      'The files it copied stay on your Quark. If it backs up again, it comes '
      'back to this list.';

  /// What the button that does it says when it is pointed at.
  static const String forgetTooltip =
      'Stop listing this computer. Its files stay on the Quark.';

  /// [n] folders, as "1 folder" or "3 folders".
  static String folders(int n) => _n(n, 'folder', 'folders');

  /// [n] files, as "1 file" or "12,400 files".
  static String files(int n) => _n(n, 'file', 'files');

  /// [n] with a comma between thousands.
  static String count(int n) => PhoneBackupText.count(n);

  static String _n(int n, String one, String many) =>
      '${count(n)} ${n == 1 ? one : many}';
}
