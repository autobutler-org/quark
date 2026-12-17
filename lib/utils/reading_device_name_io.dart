import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:quark/utils/phone_info.dart';

/// Resolves this native device's human-readable name for reading sync (#4849):
/// the phone model on iOS and Android, or the local hostname on desktop.
Future<String> platformReadingDeviceName() async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.iOS:
      final model = (await phoneModel()).trim();
      return model.isNotEmpty ? model : 'iPhone or iPad';
    case TargetPlatform.android:
      final model = (await phoneModel()).trim();
      return model.isNotEmpty ? model : 'Android device';
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
    case TargetPlatform.linux:
    case TargetPlatform.fuchsia:
      final host = _cleanHostname(Platform.localHostname);
      if (host.isNotEmpty) return host;
      return switch (defaultTargetPlatform) {
        TargetPlatform.macOS => 'Mac',
        TargetPlatform.windows => 'Windows computer',
        _ => 'Linux computer',
      };
  }
}

String _cleanHostname(String raw) {
  var name = raw.trim();
  if (name.toLowerCase().endsWith('.local')) {
    name = name.substring(0, name.length - '.local'.length).trim();
  }
  if (name.isEmpty || name.toLowerCase() == 'localhost') return '';
  return name;
}
