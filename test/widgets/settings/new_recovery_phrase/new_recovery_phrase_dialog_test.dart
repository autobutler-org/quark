import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/settings/new_recovery_phrase/new_recovery_phrase_dialog.dart';

/// #5225: anyone can make a new recovery phrase from Settings, so the dialog
/// says the old one stops working and an envelope holding it needs replacing.
void main() {
  testWidgets('says the old phrase stops working and its envelope needs '
      'replacing', (tester) async {
    final passwords = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NewRecoveryPhraseDialog(
            onSubmit: passwords.add,
            onCancel: () {},
            onDone: () {},
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('old phrase stops working'), findsOneWidget);
    expect(find.textContaining('envelope'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('new_recovery_phrase_password_field')),
      'hunter2',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('new_recovery_phrase_submit')));
    expect(passwords, ['hunter2']);
  });
}
