import 'package:quark/models/phone_backup.dart';

/// Tuning for phone backup (#4162).
abstract final class PhoneBackupConfig {
  /// The folder in the account's home, or in the shared library (#4181),
  /// that every phone's backup sits under.
  static const String folderName = 'Phone backup';

  /// Whether [path] is a phone backup folder or a folder inside one: a
  /// home's, `users/<name>/Phone backup/...` on any drive, or the shared
  /// library's, `groups/<group>/Shared library/Phone backup/...` (#4181).
  /// Files offers Restore to this phone there (#4167).
  static bool isBackupFolder(String path) {
    final segments = path.split('/').where((s) => s.isNotEmpty).toList();
    return switch (segments) {
      ['users', _, folderName, ...] => true,
      ['groups', _, 'Shared library', folderName, ...] => true,
      _ => false,
    };
  }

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

  /// How often a run waiting for Wi-Fi looks for it again while Quark is on
  /// screen (#5564).
  static const Duration wifiRecheckInterval = Duration(seconds: 30);

  /// How many of the newest photos and videos a short background wake
  /// backs up (#4164). iOS gives an app refresh about 30 seconds.
  static const int refreshWakeMaxFiles = 5;

  /// The smallest file handed to the phone's own background uploader
  /// rather than sent by the app (#4164): a file this large is a video that
  /// would not finish before iOS suspends the app.
  static const int handOffMinBytes = 32 * 1024 * 1024;

  /// [handOffMinBytes] for a run with the app open (#5568), so ordinary
  /// photos go on uploading once the person leaves the app. Anything smaller
  /// the app sends in a moment by itself, and handing it over would take a
  /// place a real photo needs.
  ///
  /// A background wake keeps to [handOffMinBytes]: iOS may put off what is
  /// handed over while the app is not on screen, and the wake can send an
  /// ordinary photo at once.
  static const int openHandOffMinBytes = 512 * 1024;

  /// How many files may be with the background uploader at once, whichever
  /// run handed them over. Each holds an upload session open on the Quark,
  /// which allows 32 per account: two iPhones on one account take 24, which
  /// leaves room for what the apps send themselves.
  static const int maxHandOffs = 12;

  /// How many of [maxHandOffs] may be [handOffMinBytes] or more. The phone
  /// keeps each file until it is sent, so this is what bounds the space:
  /// the other eight come to less than 256 MiB.
  static const int maxLargeHandOffs = 4;

  /// The free space an ordinary photo handed over must leave on the phone.
  /// With less, the app sends it from the original instead.
  static const int handOffMinFreeBytes = 512 * 1024 * 1024;

  /// How often a run looks at what the background uploader has finished,
  /// while it wants a free place or waits for its own files at the end.
  static const Duration handOffCheckEvery = Duration(seconds: 2);

  /// How many looks in a row at the end of a run may find nothing finished
  /// before it stops waiting. The next run records what lands after that.
  static const int maxIdleHandOffChecks = 10;

  /// How many originals are fetched from iCloud at once (#5570). Each is a
  /// temporary copy on the phone until the Quark has it.
  static const int maxICloudDownloads = 2;

  /// How many downloads in a row may fail before a run leaves the rest in
  /// iCloud for the next one: iCloud is out of reach, not the photo.
  static const int maxConsecutiveDownloadFailures = 3;

  /// The free space a download from iCloud must leave on the phone.
  static const int iCloudMinFreeBytes = 512 * 1024 * 1024;

  /// How often a download from iCloud checks that the run still wants it and
  /// that the phone is still on Wi-Fi with Wi-Fi only on.
  static const Duration iCloudCheckEvery = Duration(seconds: 1);

  /// How long backup may be on without finishing a run before the Phone
  /// backup screen warns (#4166) and the phone itself reminds (#5572).
  static const Duration catchUpAfter = Duration(days: 7);

  /// The edge of a failed item's thumbnail on the Phone backup screen, in
  /// pixels.
  static const int thumbnailSize = 160;

  /// How old a photo has to be, from when it was taken, for "Older than 30
  /// days" to offer it when freeing up space (#4168).
  static const Duration freeUpMinAge = Duration(days: 30);

  /// How many photos one deletion prompt asks the phone about. Android hands
  /// the whole list to the system in one message, which has a size limit.
  static const int freeUpBatchSize = 2000;

  /// How many files a background run has to send before Android shows a
  /// progress notification and keeps it alive as a `dataSync` foreground
  /// service, as long work there must (#4165). A handful is done before it
  /// matters.
  static const int foregroundServiceThreshold = 10;

  /// How long a background run gets to wrap up once the phone has taken its
  /// time back. iOS ends an app that takes much longer than this to answer,
  /// and the next run carries on from what the Quark holds.
  static const Duration stoppedRunGrace = Duration(seconds: 3);

  /// How long a background wake waits for its remote connection to close
  /// before it tells the phone it is done.
  static const Duration disconnectTimeout = Duration(seconds: 5);
}

/// Every sentence phone backup shows that is not an error (#4162). Error
/// copy stays in `Errors`.
abstract final class PhoneBackupText {
  /// The settings section's title.
  static const String title = 'Phone backup';

  /// What the section says backup does.
  static const String description =
      'Copies photos and videos from this phone to your Quark.';

  /// The switch.
  static const String enable = 'Back up this phone';

  /// The card in Photos while backup is off (#5571).
  static const String offerTitle = "Back up this phone's photos?";

  /// Under [offerTitle].
  static const String offerDetail =
      'Quark can copy them to your Quark at home. Nothing is deleted from '
      'this phone.';

  /// The button that turns backup on from the card.
  static const String offerTurnOn = 'Turn on photo backup';

  /// The Wi-Fi switch and what it means.
  static const String wifiOnly = 'Wi-Fi only';

  /// Under the Wi-Fi switch.
  static const String wifiOnlyDetail = 'Skip mobile data.';

  /// The question asked once when backup is first turned on (#5565).
  static const String mobileDataTitle =
      "Also use mobile data when you're away?";

  /// Under the [mobileDataTitle] question.
  static const String mobileDataDetail =
      'Photos and videos can use a lot of data. You can change this later in '
      'Settings.';

  /// The answer that turns [wifiOnly] off.
  static const String mobileDataAllow = 'Use mobile data';

  /// The charging switch (#4164).
  static const String chargingOnly = 'Only while charging';

  /// Under the charging switch.
  static const String chargingOnlyDetail = 'Background backup only.';

  /// What the section says about backing up while Quark is closed on an
  /// iPhone (#4164).
  static const String backgroundNote =
      'Runs in the background on Wi-Fi while charging, or when Quark opens.';

  /// What the section says about backing up while Quark is closed on
  /// Android (#4165).
  static const String backgroundNoteAndroid =
      'Runs periodically in the background, or right away when Quark opens.';

  /// The storage device row.
  static const String device = 'Storage device';

  /// The storage device row before one is chosen.
  static const String noDevice = 'Not chosen yet';

  /// The name of the Quark's own drive in the storage device row.
  static const String builtInStorage = 'Built-in storage';

  /// The phone name field.
  static const String phoneName = 'Phone name';

  /// Under the phone name field.
  static const String phoneNameDetail = 'Folder inside "Phone backup".';

  /// The switch that sends new photos to the shared library (#4181).
  static const String toSharedLibrary = 'Back up new photos to shared library';

  /// Under the [toSharedLibrary] switch.
  static const String toSharedLibraryDetail =
      'Saved to built-in storage for the shared library.';

  /// Shown when the phone lets the app read only some photos.
  static const String limitedAccess =
      'Only the photos you allowed Quark to see will be backed up.';

  /// The button beside [limitedAccess].
  static const String changeAccess = 'Change which photos';

  /// Shown when the phone lets the app read no photos.
  static const String noAccess =
      "Quark isn't allowed to see your photos. Allow it in this phone's "
      'settings to back them up.';

  /// The row that opens freeing up space, and the dialog's title.
  static const String freeUp = 'Free up space on this phone';

  /// Under the [freeUp] row.
  static const String freeUpDetail = 'Delete backed-up photos from this phone.';

  /// The scope choice for items taken more than 30 days ago.
  static const String freeUpOlder = 'Older than 30 days';

  /// The scope choice for everything backed up.
  static const String freeUpEverything = 'Everything backed up';

  /// The favorites switch.
  static const String freeUpFavorites = 'Include favorites';

  /// Under the favorites switch.
  static const String freeUpFavoritesDetail =
      'Photos you marked as favorites on this phone stay unless this is on.';

  /// Shown while the phone's library is read.
  static const String freeUpChecking = 'Checking what your Quark holds';

  /// Shown when nothing in the chosen scope can be removed.
  static const String freeUpNothing =
      'Nothing to remove. Only photos and videos backed up from this phone '
      'and still on your Quark can be removed.';

  /// The button that deletes.
  static const String freeUpDelete = 'Delete from this phone';

  /// The one confirmation: [count] items taking [size].
  static String freeUpConfirm(int count, String size) =>
      'Delete ${items(count)} ($size) from this phone? They stay on your '
      'Quark. The phone keeps them in its recently deleted items for 30 '
      'days.';

  /// Shown when the phone has no trash (Android 10 and earlier).
  static const String freeUpUnsupported =
      'This phone has no trash to move photos into, so Quark leaves them '
      'where they are. Freeing up space needs Android 11 or later.';

  /// Shown when the person said no to the phone's own prompt.
  static const String freeUpCanceled = 'Nothing was deleted.';

  /// Shown when the Quark did not confirm holding any of them just now.
  static const String freeUpUnconfirmed =
      "Your Quark couldn't confirm it still holds these, so nothing was "
      'deleted.';

  /// What was removed: [count] items taking [size].
  static String freeUpDone(int count, String size) =>
      'Removed ${items(count)} ($size) from this phone. The space comes back '
      "once they leave the phone's recently deleted items, or right away if "
      'you empty them there.';

  /// "1 photo or video" or "1,240 photos and videos".
  static String items(int count) => count == 1
      ? '1 photo or video'
      : '${PhoneBackupText.count(count)} photos and videos';

  /// The Phone backup screen's title, and the Settings row that opens it
  /// (#4166).
  static const String statusTitle = 'Backup status';

  /// Under the Settings row that opens the Phone backup screen.
  static const String statusDetail = 'Backed up, remaining, and failed items';

  /// Shown on the Phone backup screen while backup is off.
  static const String off =
      'Phone backup is off. Turn it on in Settings to copy this phone\'s '
      'photos to your Quark.';

  /// The warning on the Phone backup screen when no run has finished in
  /// [PhoneBackupConfig.catchUpAfter].
  static const String catchUpWarning =
      "This phone hasn't backed up in 7 days. Open Quark on Wi-Fi to catch "
      'up.';

  /// The first line of the phone's own reminder that nothing has backed up
  /// for [days] days (#5572).
  static String reminderTitle(int days) =>
      "Your photos haven't backed up in $days days";

  /// The rest of the reminder: what to do about it.
  static String reminderBody({required bool wifiOnly}) =>
      wifiOnly ? 'Open Quark on Wi-Fi to catch up.' : 'Open Quark to catch up.';

  /// The last backup on the Phone backup screen: "2 hours ago", or "Not yet"
  /// before a run has finished.
  static String lastBackup(DateTime? at, {DateTime? now}) =>
      at == null ? 'Not yet' : _capitalized(ago(at, now: now));

  /// A failed item whose file name the phone could not give.
  static const String unnamedItem = 'Photo or video';

  /// The title of the screen listing what is not on the Quark yet (#4452).
  static const String pendingTitle = 'Not on the Quark yet';

  /// How many of this phone's photos and videos are not on the Quark yet:
  /// the Phone backup screen's row, the Photos banner and the heading of
  /// the list.
  static String pendingCount(int pending) => pending == 0
      ? 'Everything on this phone is on the Quark'
      : '${count(pending)} not on the Quark yet';

  /// Where an item not on the Quark yet stands, for every state but a
  /// failure, which `Errors.phoneBackupFailure` words.
  static String itemState(PhoneBackupItemState state) => switch (state) {
    PhoneBackupItemState.waiting => 'Waiting',
    PhoneBackupItemState.uploading => 'Uploading',
    PhoneBackupItemState.waitingOnICloud => 'Waiting on iCloud',
    PhoneBackupItemState.removedFromQuark => 'Deleted on Quark',
    PhoneBackupItemState.failed => "Couldn't be backed up",
  };

  /// Shown when the Quark could not be reached to confirm the phone's backup
  /// record (#4736).
  static const String unverifiedOffline =
      "Couldn't reach your Quark to confirm these counts. Showing this "
      "phone's last record.";

  /// Shown above the list when the phone lets Quark see only some photos.
  static const String pendingLimited =
      'Quark can only check the photos you allowed it to see. Others on '
      'this phone may not be on your Quark.';

  /// Shown above the list when the phone is too full to get more originals
  /// from iCloud (#5570).
  static const String lowOnSpace =
      'This phone is low on space, so Quark stopped getting photos from '
      'iCloud. Free up some space to carry on.';

  /// The note above the list: why it may be incomplete, unverified, or will
  /// not move, null when there is nothing to say.
  static String? pendingNote({
    required PhoneBackupAccess? access,
    required bool enabled,
    bool unverified = false,
    bool isLowOnSpace = false,
  }) {
    if (access == PhoneBackupAccess.denied) return noAccess;
    final notes = [
      if (!enabled) off,
      if (access == PhoneBackupAccess.limited) pendingLimited,
      if (unverified) unverifiedOffline,
      if (isLowOnSpace) lowOnSpace,
    ];
    return notes.isEmpty ? null : notes.join(' ');
  }

  /// Shown in place of the list when the phone's library could not be read.
  static const String pendingUnknown =
      "Quark couldn't check the photos on this phone.";

  /// Shown in place of the list when nothing is left, with the newest
  /// capture date on the Quark already formatted as [newest]. With
  /// [limited], it speaks only for the photos Quark was allowed to see.
  static String nothingPending(String? newest, {bool limited = false}) {
    final all = limited
        ? 'Every photo and video Quark is allowed to see is on your Quark.'
        : 'Every photo and video on this phone is on your Quark.';
    return newest == null
        ? all
        : '$all The newest one there was taken on $newest.';
  }

  static String _capitalized(String text) =>
      text.isEmpty ? text : '${text[0].toUpperCase()}${text.substring(1)}';

  /// The Photos status line for [status], or null when there is nothing to
  /// say. [now] is the time to measure "just now" from.
  static String? statusLine(PhoneBackupStatus status, {DateTime? now}) {
    switch (status.phase) {
      case PhoneBackupPhase.idle:
        return null;
      case PhoneBackupPhase.running:
        final getting = status.gettingFromICloud;
        if (getting > 0) {
          return 'Getting ${count(getting)} '
              '${getting == 1 ? 'photo' : 'photos'} from iCloud';
        }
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
            '${count(status.waitingOnICloud)} waiting on iCloud'
                '${status.isLowOnSpace ? ' until this phone has more space' : ''}',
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
