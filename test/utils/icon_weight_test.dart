import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// #4100: no raw `Icons.` outside the catalog.
void main() {
  test('production code draws QuarkIcons, not Icons', () {
    final icon = RegExp(r'(?<![A-Za-z0-9_])Icons\.');
    final offenders = <String>[];
    for (final path in _dartFiles(_scanRoots)) {
      final source = _stripComments(File(path).readAsStringSync());
      final lines = source.split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (icon.hasMatch(lines[i])) {
          offenders.add('$path:${i + 1}: ${lines[i].trim()}');
        }
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'Add a QuarkIcons alias and call that. Doc comments may still name Icons.',
    );
  });
}

const _scanRoots = [
  'lib',
  'packages/quark_widgets/lib',
  'packages/data_table/lib',
  'packages/quark_slides/lib',
];

Iterable<String> _dartFiles(List<String> roots) sync* {
  for (final root in roots) {
    for (final entity in Directory(root).listSync(recursive: true)) {
      if (entity is File && entity.path.endsWith('.dart')) yield entity.path;
    }
  }
}

/// Source with `//` and `/* */` comments removed, so an example in a doc can
/// still mention `Icons.`.
String _stripComments(String source) {
  final out = StringBuffer();
  var block = false;
  for (final line in source.split('\n')) {
    if (block) {
      final end = line.indexOf('*/');
      if (end < 0) {
        out.writeln();
        continue;
      }
      block = false;
      out.writeln(_withoutLineComment(line.substring(end + 2)));
      continue;
    }
    final start = _blockStart(line);
    if (start >= 0) {
      final end = line.indexOf('*/', start + 2);
      if (end >= 0) {
        out.writeln(
          _withoutLineComment(
            line.substring(0, start) + line.substring(end + 2),
          ),
        );
      } else {
        block = true;
        out.writeln(_withoutLineComment(line.substring(0, start)));
      }
      continue;
    }
    out.writeln(_withoutLineComment(line));
  }
  return out.toString();
}

int _blockStart(String line) {
  final codeEnd = _lineCommentIndex(line);
  final code = codeEnd < 0 ? line : line.substring(0, codeEnd);
  var quote = '';
  for (var i = 0; i < code.length; i++) {
    if (quote.isNotEmpty) {
      if (code.startsWith(quote, i)) {
        i += quote.length - 1;
        quote = '';
      }
      continue;
    }
    if (code.startsWith("'''", i) || code.startsWith('"""', i)) {
      quote = code.substring(i, i + 3);
      i += 2;
      continue;
    }
    if (code[i] == "'" || code[i] == '"') {
      quote = code[i];
      continue;
    }
    if (code.startsWith('/*', i)) return i;
  }
  return -1;
}

String _withoutLineComment(String line) {
  final index = _lineCommentIndex(line);
  return index < 0 ? line : line.substring(0, index);
}

int _lineCommentIndex(String line) {
  var quote = '';
  for (var i = 0; i < line.length; i++) {
    if (quote.isNotEmpty) {
      if (line.startsWith(quote, i)) {
        i += quote.length - 1;
        quote = '';
      } else if (quote.length == 1 && line[i] == '\\') {
        i++;
      }
      continue;
    }
    if (line.startsWith("'''", i) || line.startsWith('"""', i)) {
      quote = line.substring(i, i + 3);
      i += 2;
      continue;
    }
    if (line[i] == "'" || line[i] == '"') {
      quote = line[i];
      continue;
    }
    if (line.startsWith('//', i)) return i;
  }
  return -1;
}
