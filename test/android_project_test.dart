import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What the Android app asks the system for lives in a manifest nothing in
/// Dart reads.
void main() {
  test('the camera is for voice rooms, and no phone needs one (#5845)', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(manifest, contains('"android.permission.CAMERA"'));
    // Google Play takes the permission to mean that both are required.
    for (final feature in ['camera', 'camera.autofocus']) {
      expect(
        manifest,
        matches(
          RegExp(
            '<uses-feature android:name="android.hardware.$feature" '
            r'android:required="false" ?/>',
          ),
        ),
      );
    }
  });
}
