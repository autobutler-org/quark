import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/file_browser/new_file_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// [showNewFileDialog] offers `.qdoc` and `.qsheet` only when the account
/// holds [AppId.docs] and [AppId.sheets] respectively (#4119).
void main() {
  tearDown(AppSettings.instance.clearApps);

  Future<void> openDialog(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showNewFileDialog(context),
              child: const Text('New'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('New'));
    await tester.pumpAndSettle();
  }

  testWidgets('hides Document and Spreadsheet when neither editor is granted', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files]);

    await openDialog(tester);

    expect(find.byType(NewFileDialog), findsOneWidget);
    expect(find.text('Document'), findsNothing);
    expect(find.text('Spreadsheet'), findsNothing);
    expect(find.text('Generic File'), findsOneWidget);
  });

  testWidgets('offers only Document when docs is granted without sheets', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files, AppId.docs]);

    await openDialog(tester);

    expect(find.text('Document'), findsOneWidget);
    expect(find.text('Spreadsheet'), findsNothing);
    expect(find.text('Generic File'), findsOneWidget);
  });

  testWidgets('offers only Spreadsheet when sheets is granted without docs', (
    tester,
  ) async {
    AppSettings.instance.setApps([AppId.files, AppId.sheets]);

    await openDialog(tester);

    expect(find.text('Document'), findsNothing);
    expect(find.text('Spreadsheet'), findsOneWidget);
    expect(find.text('Generic File'), findsOneWidget);
  });
}
