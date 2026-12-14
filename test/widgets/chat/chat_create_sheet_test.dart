import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/chat/chat_create_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart';

/// The sheet a phone's `+` button opens over the chat channel list (#4232):
/// each row closes the sheet, then runs its action.
void main() {
  for (final (key, action) in [
    ('chat_new_channel', 'new channel'),
    ('chat_message_someone', 'message someone'),
  ]) {
    testWidgets('$key closes the sheet, then runs $action', (tester) async {
      setViewport(tester, const Size(360, 640));
      final ran = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => ChatCreateSheet.show(
                  context,
                  onNewChannel: () => ran.add('new channel'),
                  onMessageSomeone: () => ran.add('message someone'),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Start a conversation'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pumpAndSettle();

      expect(ran, [action]);
      expect(find.byType(ChatCreateSheet), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
