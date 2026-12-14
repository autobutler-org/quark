import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/line_diff.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The line diff behind a version comparison (#2992).
void main() {
  String render(List<TextDiffLine> lines) => [
    for (final line in lines)
      switch (line.kind) {
        TextDiffKind.unchanged => '  ${line.text}',
        TextDiffKind.added => '+ ${line.text}',
        TextDiffKind.removed => '- ${line.text}',
        TextDiffKind.skipped => '@ ${line.skipped}',
      },
  ].join('\n');

  test('identical texts have no rows', () {
    expect(lineDiff('a\nb\n', 'a\nb\n'), isEmpty);
    expect(lineDiff('', ''), isEmpty);
    expect(lineDiff('a\r\nb', 'a\nb\n'), isEmpty, reason: 'line endings');
  });

  test('a changed line reads as removed then added, with numbers', () {
    final lines = lineDiff('a\nb\nc', 'a\nB\nc');

    expect(render(lines), '  a\n- b\n+ B\n  c');
    expect(lines[1].oldNumber, 2);
    expect(lines[1].newNumber, isNull);
    expect(lines[2].newNumber, 2);
    expect(lines[2].oldNumber, isNull);
    expect(lines[3].oldNumber, 3);
    expect(lines[3].newNumber, 3);
  });

  test('matches lines in the middle, not only the ends', () {
    expect(
      render(lineDiff('x\na\nb\nc\ny', 'z\na\nc\nb\ny')),
      '- x\n+ z\n  a\n- b\n  c\n+ b\n  y',
    );
  });

  test('from empty and to empty', () {
    expect(render(lineDiff('', 'a\nb')), '+ a\n+ b');
    expect(render(lineDiff('a\nb', '')), '- a\n- b');
  });

  test('folds unchanged runs longer than the context into a gap', () {
    final before = [for (var i = 0; i < 20; i++) 'line $i'].join('\n');
    final after = before.replaceFirst('line 10', 'changed');

    expect(
      render(lineDiff(before, after, context: 2)),
      '@ 8\n  line 8\n  line 9\n- line 10\n+ changed\n  line 11\n  line 12\n'
      '@ 7',
    );
  });

  test('a middle over the table bound is a true, if longer, diff', () {
    final lines = lineDiff('a\nb\nc', 'b\nc\nd', context: 9, maxCells: 4);

    expect(render(lines), '- a\n- b\n- c\n+ b\n+ c\n+ d');
  });
}
