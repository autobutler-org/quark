// cspell:ignore bgcode gcode toolpath
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/gcode_viewer_files.dart';

/// Which files the G-code toolpath viewer takes (#3229), and where the
/// router sends them.
void main() {
  test('G-code opens in the toolpath viewer, by extension', () {
    for (final name in ['cup.gcode', 'prints/Cup.GCODE', 'a.gco', 'b.g']) {
      expect(opensInGcodeViewer(name), isTrue, reason: name);
    }
    for (final name in ['part.stl', 'gcode', 'a.nc', 'a.bgcode', 'a.txt']) {
      expect(opensInGcodeViewer(name), isFalse, reason: name);
    }
  });

  test('a /view link to G-code opens the toolpath viewer', () {
    expect(
      viewFileRedirect('prints/cup.gcode', null),
      '/gcode/prints/cup.gcode',
    );
    expect(
      viewerRouteFor('prints/cup.gco', serial: 's1'),
      '/gcode/prints/cup.gco?serial=s1',
    );
  });
}
