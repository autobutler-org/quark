import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/qsheet_tab.dart';

/// #5892: the Quark's Excel export reads each formula's result from the saved
/// sheet, since it cannot calculate.
void main() {
  test('a tab saves the results of its formulas as they are now', () {
    final tab = QsheetTab.fromJson({
      'name': 'Budget',
      'data': {
        'rows': [
          ['2', '3', '=SUM(A1:B1)'],
        ],
      },
      // Left by an earlier save, and wrong by now.
      'results': [
        {'row': 0, 'col': 2, 'value': 99},
      ],
    });
    addTearDown(tab.dispose);
    expect(tab.toJson()['results'], [
      {'row': 0, 'col': 2, 'value': 5.0},
    ]);
  });
}
