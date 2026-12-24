import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:quark/services/storage_service.dart' show StorageDevice;
import 'package:quark/utils/error_text.dart' show isPhonePlatform;

/// Plain-language wording for offline books (#4920), kept in one place so book
/// menus, About this book, reader menus, badges, banners, and storage
/// summaries agree.
///
/// Uses "this phone" on iOS and Android and "this device" on desktop
/// platforms.
abstract final class BookOfflineText {
  /// How copy names the local device: `'this phone'` on iOS/Android and
  /// `'this device'` on desktop.
  static String deviceNoun([TargetPlatform? platform]) =>
      isPhonePlatform(platform) ? 'this phone' : 'this device';

  /// Menu and sheet action that starts saving a book offline.
  static String saveAction([TargetPlatform? platform]) =>
      'Save on ${deviceNoun(platform)}';

  /// Menu and sheet action that cancels an active offline download.
  static const String cancelAction = 'Cancel download';

  /// Menu and sheet action that removes a saved book from local storage.
  static String removeAction([TargetPlatform? platform]) =>
      'Remove from ${deviceNoun(platform)}';

  /// Plain badge shown on a saved book's row, cover, or details sheet.
  static String savedBadge([TargetPlatform? platform]) =>
      'Saved on ${deviceNoun(platform)}';

  /// Badge text with exact on-disk size, e.g. `"Saved on this phone · 14.2 MB"`.
  static String savedWithSize(int bytes, [TargetPlatform? platform]) =>
      bytes > 0
      ? '${savedBadge(platform)} · ${StorageDevice.formatBytes(bytes)}'
      : savedBadge(platform);

  /// Plain headline for the Books offline banner when the Quark is unreachable.
  static String offlineBannerHeadline([TargetPlatform? platform]) =>
      'Offline — showing books saved on ${deviceNoun(platform)}';

  /// Plain subtitle for the Books offline banner describing queued reading
  /// positions waiting to sync back.
  static String offlineBannerDetail(int pendingPositions) {
    if (pendingPositions <= 0) {
      return 'Reading progress will sync when you reconnect.';
    }
    return pendingPositions == 1
        ? '1 reading position will sync when you reconnect.'
        : '$pendingPositions reading positions will sync when you reconnect.';
  }

  /// Empty-state headline shown when Books opens offline with no saved books.
  static const String offlineEmptyHeadline = "You're offline";

  /// Empty-state guidance shown when Books opens offline with no saved books.
  static String offlineEmptySubtext([TargetPlatform? platform]) =>
      'No books are saved on ${deviceNoun(platform)} yet. When you are back '
      'online, open a book\'s menu and choose "${saveAction(platform)}".';

  /// Plain-words summary of local offline book storage usage.
  static String storageSummary({
    required int bookCount,
    required int usedBytes,
    int? limitBytes,
    TargetPlatform? platform,
  }) {
    final noun = deviceNoun(platform);
    if (bookCount <= 0) {
      return 'No books saved on $noun.';
    }
    final countLabel = bookCount == 1 ? '1 book' : '$bookCount books';
    final usedLabel = StorageDevice.formatBytes(usedBytes);
    if (limitBytes != null && limitBytes > 0) {
      return '$countLabel · $usedLabel of '
          '${StorageDevice.formatBytes(limitBytes)} used on $noun';
    }
    return '$countLabel · $usedLabel used on $noun';
  }

  /// Confirmation body when removing a saved book while offline with unsynced
  /// reading progress.
  static String removeWhileOfflineNote([TargetPlatform? platform]) =>
      'Removing this book frees space on ${deviceNoun(platform)}. Your '
      'reading position will still sync when you reconnect.';

  /// Snackbar shown when a book finishes saving locally.
  static String savedNotice(String title, [TargetPlatform? platform]) =>
      '"$title" saved on ${deviceNoun(platform)}.';

  /// Snackbar shown after removing a saved book locally.
  static String removedNotice(String title, [TargetPlatform? platform]) =>
      '"$title" removed from ${deviceNoun(platform)}.';
}
