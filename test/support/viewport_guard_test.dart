import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards against post-#3760 drift back to direct `tester.view.physicalSize =`
/// assignments in app tests. Use `setViewport`, `pumpApp`, `pumpRouted`, or
/// `testBothViewports` from `test/support/pump.dart` instead.
void main() {
  const allowed = {
    // Mid-test responsive breakpoint resizes.
    'test/pages/file_browser_split_view_page_test.dart',
    'test/pages/photos_page_layout_test.dart',
    // Pre-#3760 custom viewport setups.
    'test/pages/image_viewer_gestures_test.dart',
    'test/pages/image_viewer_swipe_test.dart',
    'test/widgets/settings/network_drive_section_test.dart',
    // Migrated in sibling PR F1; kept here so CI stays green in either order.
    'test/widgets/settings/webdav_mount_guide_card_test.dart',
  };
  final assignment = RegExp(r'\btester\.view\.physicalSize\s*=');

  test('app tests size the viewport through shared support helpers', () {
    final violations = <String>[];
    for (final entity in Directory('test').listSync(recursive: true)) {
      if (entity is! File) continue;
      final path = entity.path.replaceAll('\\', '/');
      if (!path.endsWith('_test.dart')) continue;
      if (path == 'test/support/viewport_guard_test.dart') continue;
      if (allowed.contains(path)) continue;

      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        if (assignment.hasMatch(line)) {
          violations.add('$path:${i + 1}: ${line.trim()}');
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason:
          'Use setViewport, pumpApp, pumpRouted, or testBothViewports from '
          'test/support/pump.dart instead of assigning '
          'tester.view.physicalSize directly:\n${violations.join('\n')}',
    );
  });
}
