import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The desktop apps bundle the libmpv that decodes video. With media_kit's
/// audio-only one they still build, launch and play music, and then every
/// video fails (#5678).
void main() {
  for (final (platform, path) in [
    ('macos', 'macos/Flutter/GeneratedPluginRegistrant.swift'),
    ('windows', 'windows/flutter/generated_plugins.cmake'),
  ]) {
    test('the $platform app bundles the libmpv with video', () {
      final plugins = File(path).readAsStringSync();
      expect(plugins, contains('media_kit_libs_${platform}_video'));
      expect(plugins, isNot(contains('media_kit_libs_${platform}_audio')));
    });
  }

  test('the Windows build does not stub the video plugin out', () {
    expect(
      File('windows/CMakeLists.txt').readAsStringSync(),
      isNot(contains('MEDIA_KIT_LIBS_AVAILABLE')),
    );
  });
}
