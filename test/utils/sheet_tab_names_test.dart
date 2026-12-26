import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/sheet_tab_names.dart';

void main() {
  test('nextSheetName picks one past the highest matching name', () {
    for (final (existing, expected) in [
      (const <String>[], 'Sheet 1'),
      (const ['Sheet 1', 'Sheet 3'], 'Sheet 4'),
      (const ['sheet 2', 'Budget', 'Sheet 2b'], 'Sheet 3'),
    ]) {
      expect(nextSheetName(existing), expected, reason: '$existing');
    }
  });

  test('copySheetName appends (copy) and numbers further copies', () {
    for (final (name, existing, expected) in [
      ('Budget', const ['Budget'], 'Budget (copy)'),
      ('Budget', const ['Budget', 'budget (COPY)'], 'Budget (copy 2)'),
      (
        'Budget',
        const ['Budget', 'Budget (copy)', 'Budget (copy 2)'],
        'Budget (copy 3)',
      ),
    ]) {
      expect(copySheetName(name, existing), expected, reason: '$existing');
    }
  });

  test('sheetNameError validates blank, duplicate and case-changed names', () {
    const names = ['Sheet 1', 'Budget'];
    for (final (candidate, index, expected) in [
      ('   ', 0, Errors.nameBlank),
      ('budget', 0, Errors.sheetNameTaken),
      ('BUDGET', 1, null),
      ('Totals', 0, null),
    ]) {
      expect(
        sheetNameError(candidate, names, index),
        expected,
        reason: '$candidate@$index',
      );
    }
  });
}
