import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The app's own channel to the phone (#4162): `MainActivity` on Android and
/// `AppDelegate` on iOS answer `isOnWifi` and `deviceModel`, and iOS answers
/// `isCharging` (#4164).
const phoneInfoChannel = MethodChannel('org.autobutler.quark/phone');

bool get _isPhone =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);

/// Whether the phone's connection is Wi-Fi right now.
///
/// False on a mobile connection and whenever the phone does not say, so a
/// Wi-Fi-only job never spends mobile data on a guess. Always false off iOS
/// and Android.
Future<bool> phoneIsOnWifi() async {
  if (!_isPhone) return false;
  try {
    return await phoneInfoChannel.invokeMethod<bool>('isOnWifi') ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// The phone's model as its maker names it, such as `Pixel 8` or `iPhone`,
/// or an empty string where the platform does not say.
Future<String> phoneModel() async {
  if (!_isPhone) return '';
  try {
    return await phoneInfoChannel.invokeMethod<String>('deviceModel') ?? '';
  } on PlatformException {
    return '';
  } on MissingPluginException {
    return '';
  }
}

/// Whether the phone is plugged in, charging or full (#4164).
///
/// False whenever the phone does not say, so a charging-only backup never
/// runs on battery on a guess. Always false off iOS and Android.
Future<bool> phoneIsCharging() async {
  if (!_isPhone) return false;
  try {
    return await phoneInfoChannel.invokeMethod<bool>('isCharging') ?? false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
