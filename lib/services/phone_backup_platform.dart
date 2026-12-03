import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/models/phone_backup.dart';

/// The app's channel to Android's side of phone backup (#4165).
/// `PhoneBackupChannel.kt` answers it in every Flutter engine the app runs:
/// the app's own and the one a background wake starts.
const phoneBackupChannel = MethodChannel('org.autobutler.quark/phone_backup');

/// What phone backup asks Android for (#4165): the lock every run holds,
/// when to wake a background run, and the notification a long one shows.
///
/// Every call is a no-op off Android. iOS runs backup only in the app's own
/// engine for now, so [tryLock] always succeeds there.
abstract final class PhoneBackupPlatform {
  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    if (!_isAndroid) return null;
    try {
      return await phoneBackupChannel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('[phone_backup_platform.dart] $method failed: $e');
      return null;
    }
  }

  /// Takes the lock a run holds while it goes. One lock serves the whole
  /// app process, so a run the app started and one a background wake
  /// started never overlap. False when another run holds it.
  ///
  /// Where Android does not answer there is only the app's own engine, and
  /// the controller's own flag is the lock, so it answers true.
  static Future<bool> tryLock() async => await _invoke<bool>('tryLock') ?? true;

  /// Gives back the lock [tryLock] took.
  static Future<void> unlock() => _invoke<void>('unlock');

  /// Tells Android when to wake a background run for [settings]: about
  /// every hour, and soon after a new photo or video, on Wi-Fi when
  /// [PhoneBackupSettings.wifiOnly] is on and on a charger when
  /// [PhoneBackupSettings.chargingOnly] is. Null, or backup off, cancels
  /// both.
  static Future<void> schedule(PhoneBackupSettings? settings) =>
      settings == null || !settings.enabled
      ? _invoke<void>('cancel')
      : _invoke<void>('schedule', {
          'wifiOnly': settings.wifiOnly,
          'chargingOnly': settings.chargingOnly,
        });

  /// Asks to post notifications, which Android 13 and later want before a
  /// long background run can show its progress. Answers at once; the
  /// system dialog decides on its own.
  static Future<void> requestNotifications() =>
      _invoke<void>('requestNotifications');

  /// Tells the background wake how a run is going. [title] and [text] are
  /// the notification's; [foreground] asks for a `dataSync` foreground
  /// service, which a long run needs to be let finish.
  static Future<void> progress({
    required String title,
    required String text,
    required bool foreground,
  }) => _invoke<void>('progress', {
    'title': title,
    'text': text,
    'foreground': foreground,
  });

  /// Tells the background wake its run is over, so the engine can go.
  static Future<void> finished() => _invoke<void>('finished');
}
