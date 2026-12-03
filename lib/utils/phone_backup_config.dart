import 'package:quark/models/phone_backup.dart';

/// Tuning for phone backup (#4162).
abstract final class PhoneBackupConfig {
  /// The folder in the account's home that every phone's backup sits under.
  static const String folderName = 'Phone backup';

  /// The folder a phone with no name and no known model backs up to.
  static const String fallbackPhoneName = 'Phone';

  /// How many files go to the Quark at once. Two keeps a home uplink usable
  /// for whatever else the phone is doing.
  static const int maxConcurrentUploads = 2;

  /// How many hashes one known-hashes request carries, the most the Quark
  /// takes.
  static const int knownHashesBatchSize = 1000;

  /// How many assets one page of the library listing asks for.
  static const int listPageSize = 500;

  /// How many times a file is sent again after the Quark answers that its
  /// bytes did not match its checksum.
  static const int checksumRetries = 1;

  /// How many times a file gets a new session after the Quark forgot the one
  /// it was using, which a restart does.
  static const int maxSessionAttempts = 3;

  /// How many files in a row may fail to reach the Quark before the run
  /// stops and waits for the next one.
  static const int maxConsecutiveUnreachable = 3;

  /// How many files a background run has to send before it shows a progress
  /// notification and asks Android for a `dataSync` foreground service, as
  /// long work there must (#4165). A handful is done before it matters.
  static const int foregroundServiceThreshold = 10;
}

/// Every sentence phone backup shows that is not an error (#4162). Error
/// copy stays in `Errors`.
abstract final class PhoneBackupText {
  /// The settings section's title.
  static const String title = 'Phone backup';

  /// What the section says backup does.
  static const String description =
      'Every photo and video on this phone is copied to your Quark. '
      'Nothing is ever deleted from this phone or your Quark.';

  /// The switch.
  static const String enable = 'Back up this phone';

  /// The Wi-Fi switch and what it means.
  static const String wifiOnly = 'Wi-Fi only';

  /// Under the Wi-Fi switch.
  static const String wifiOnlyDetail =
      'Wait for Wi-Fi instead of using mobile data.';

  /// The charging switch.
  static const String chargingOnly = 'Only while charging';

  /// Under the charging switch.
  static const String chargingOnlyDetail =
      'Wait until this phone is plugged in.';

  /// The storage device row.
  static const String device = 'Storage device';

  /// The storage device row before one is chosen.
  static const String noDevice = 'Not chosen yet';

  /// The name of the Quark's own drive in the storage device row.
  static const String builtInStorage = 'Built-in storage';

  /// The phone name field.
  static const String phoneName = 'Phone name';

  /// Under the phone name field.
  static const String phoneNameDetail =
      'The folder this phone is backed up to, inside "Phone backup".';

  /// Shown when the phone lets the app read only some photos.
  static const String limitedAccess =
      'Only the photos you allowed Quark to see will be backed up.';

  /// The button beside [limitedAccess].
  static const String changeAccess = 'Change which photos';

  /// Shown when the phone lets the app read no photos.
  static const String noAccess =
      "Quark isn't allowed to see your photos. Allow it in this phone's "
      'settings to back them up.';

  /// The Photos status line for [status], or null when there is nothing to
  /// say. [now] is the time to measure "just now" from.
  static String? statusLine(PhoneBackupStatus status, {DateTime? now}) {
    switch (status.phase) {
      case PhoneBackupPhase.idle:
        return null;
      case PhoneBackupPhase.running:
        return status.total == 0
            ? 'Checking the photos on this phone'
            : 'Backing up ${count(status.backedUp)} of ${count(status.total)}';
      case PhoneBackupPhase.waitingForWifi:
        return 'Phone backup is waiting for Wi-Fi';
      case PhoneBackupPhase.waitingForCharger:
        return 'Phone backup is waiting for a charger';
      case PhoneBackupPhase.needsAccess:
        return "Phone backup can't see your photos";
      case PhoneBackupPhase.needsDevice:
        return 'Phone backup is waiting for its storage device';
      case PhoneBackupPhase.interrupted:
        return 'Phone backup will carry on when your Quark is back in reach';
      case PhoneBackupPhase.finished:
        final parts = [
          status.failed > 0
              ? "${count(status.failed)} couldn't be backed up"
              : 'Backed up ${ago(status.finishedAt, now: now)}',
          if (status.waitingOnICloud > 0)
            '${count(status.waitingOnICloud)} waiting on iCloud',
        ];
        return parts.join(' · ');
    }
  }

  /// The progress notification Android shows during a long background run
  /// (#4165): "Backing up 120 of 3,400 to your Quark".
  static String notification(PhoneBackupStatus status) =>
      'Backing up ${count(status.backedUp)} of ${count(status.total)} '
      'to your Quark';

  /// [value] with a comma between each group of three digits: `3,400`.
  static String count(int value) {
    final digits = value.abs().toString();
    final grouped = StringBuffer(value < 0 ? '-' : '');
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) grouped.write(',');
      grouped.write(digits[i]);
    }
    return grouped.toString();
  }

  /// How long ago [at] was, as it reads after "Backed up".
  static String ago(DateTime? at, {DateTime? now}) {
    if (at == null) return 'just now';
    final elapsed = (now ?? DateTime.now()).difference(at);
    if (elapsed.inMinutes < 1) return 'just now';
    if (elapsed.inHours < 1) {
      return elapsed.inMinutes == 1
          ? '1 minute ago'
          : '${elapsed.inMinutes} minutes ago';
    }
    if (elapsed.inDays < 1) {
      return elapsed.inHours == 1
          ? '1 hour ago'
          : '${elapsed.inHours} hours ago';
    }
    return elapsed.inDays == 1 ? 'yesterday' : '${elapsed.inDays} days ago';
  }
}
