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

  /// How long backup may be on without finishing a run before the Phone
  /// backup screen warns (#4166).
  static const Duration catchUpAfter = Duration(days: 7);

  /// The edge of a failed item's thumbnail on the Phone backup screen, in
  /// pixels.
  static const int thumbnailSize = 160;
}

/// Every sentence phone backup shows that is not an error (#4162). Error
/// copy stays in `Errors`.
abstract final class PhoneBackupText {
  /// The settings section's title.
  static const String title = 'Phone backup';

  /// What the section says backup does.
  static const String description =
      'Every photo and video on this phone is copied to your Quark while '
      'the app is open. Nothing is ever deleted from this phone or your '
      'Quark.';

  /// The switch.
  static const String enable = 'Back up this phone';

  /// The Wi-Fi switch and what it means.
  static const String wifiOnly = 'Wi-Fi only';

  /// Under the Wi-Fi switch.
  static const String wifiOnlyDetail =
      'Wait for Wi-Fi instead of using mobile data.';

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

  /// The Phone backup screen's title, and the Settings row that opens it
  /// (#4166).
  static const String statusTitle = 'Backup status';

  /// Under the Settings row that opens the Phone backup screen.
  static const String statusDetail =
      "What's on your Quark, what's left, and anything that failed";

  /// Shown on the Phone backup screen while backup is off.
  static const String off =
      'Phone backup is off. Turn it on in Settings to copy this phone\'s '
      'photos to your Quark.';

  /// The warning on the Phone backup screen when no run has finished in
  /// [PhoneBackupConfig.catchUpAfter].
  static const String catchUpWarning =
      "This phone hasn't backed up in 7 days. Open Quark on Wi-Fi to catch "
      'up.';

  /// The last backup on the Phone backup screen: "2 hours ago", or "Not yet"
  /// before a run has finished.
  static String lastBackup(DateTime? at, {DateTime? now}) =>
      at == null ? 'Not yet' : _capitalized(ago(at, now: now));

  /// A failed item whose file name the phone could not give.
  static const String unnamedItem = 'Photo or video';

  static String _capitalized(String text) =>
      text.isEmpty ? text : '${text[0].toUpperCase()}${text.substring(1)}';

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
