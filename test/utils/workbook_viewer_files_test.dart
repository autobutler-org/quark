import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/workbook_viewer_files.dart';

void main() {
  group('opensInWorkbookViewer', () {
    test('accepts workbook extensions case-insensitively', () {
      for (final name in [
        'budget.xlsx',
        'BUDGET.XLSX',
        'finances/macros.xlsm',
        'Finances/Macros.XlSm',
        'calc.ods',
        'finances/LEGACY.XLS',
      ]) {
        expect(opensInWorkbookViewer(name), isTrue, reason: name);
      }
    });

    test('rejects other spreadsheet and document extensions', () {
      for (final name in [
        'budget.qsheet',
        'table.csv',
        'template.ots',
        'report.docx',
        'notes.txt',
        'README',
      ]) {
        expect(opensInWorkbookViewer(name), isFalse, reason: name);
      }
    });
  });

  group('siblingQsheetPath', () {
    test('replaces the extension while preserving the folder', () {
      expect(siblingQsheetPath('budget.xlsx'), 'budget.qsheet');
      expect(
        siblingQsheetPath('finances/2026/budget.xlsm'),
        'finances/2026/budget.qsheet',
      );
      expect(siblingQsheetPath('v1.2/my.budget.xlsx'), 'v1.2/my.budget.qsheet');
      expect(siblingQsheetPath('finances/calc.ods'), 'finances/calc.qsheet');
      expect(siblingQsheetPath('legacy.xls'), 'legacy.qsheet');
    });

    test('appends .qsheet when there is no file extension', () {
      expect(siblingQsheetPath('v1.2/budget'), 'v1.2/budget.qsheet');
      expect(siblingQsheetPath('budget'), 'budget.qsheet');
    });
  });
}
