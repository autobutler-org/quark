import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// #5717: Material shows the pointing hand over these on the web only, and has
/// no theme that sets their cursor, so each one sets its own or keeps the arrow
/// in the desktop apps. Buttons, menus and checkboxes get theirs from
/// `QuarkTheme`. The package's `gallery_cursor_test.dart` hovers the result.
void main() {
  final control = RegExp(
    r'(?<![\w.])(InkWell|InkResponse|ChoiceChip|FilterChip|ActionChip'
    r'|DropdownButton(FormField)?)(<[^()\n]*>)?\(',
  );

  /// The argument list that opens just before [start], without what its nested
  /// calls are passed.
  String ownArguments(String source, int start) {
    final own = StringBuffer();
    var depth = 0;
    for (var i = start; i < source.length; i++) {
      final c = source[i];
      if ('([{'.contains(c)) depth++;
      if (')]}'.contains(c) && --depth < 0) break;
      if (depth == 0) own.write(c);
    }
    return own.toString();
  }

  test('every ink surface, chip and dropdown sets its cursor', () {
    final offenders = <String>[];
    var seen = 0;
    final sources = [
      Directory('lib'),
      for (final package in Directory('packages').listSync())
        Directory('${package.path}/lib'),
    ].where((d) => d.existsSync());
    for (final file in sources.expand((d) => d.listSync(recursive: true))) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync().replaceAll(
        RegExp(r'^\s*//.*$', multiLine: true),
        '',
      );
      for (final match in control.allMatches(source)) {
        seen++;
        final own = ownArguments(source, match.end);
        final isDropdown = match[1]!.startsWith('Dropdown');
        if (!own.contains('mouseCursor:') ||
            isDropdown && !own.contains('dropdownMenuItemMouseCursor:')) {
          offenders.add('${file.path}: ${match[1]}');
        }
      }
    }
    expect(seen, greaterThan(100));
    expect(offenders, isEmpty);
  });
}
