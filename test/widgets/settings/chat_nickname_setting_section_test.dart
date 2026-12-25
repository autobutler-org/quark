import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/chat_nickname_setting_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_nicknames.dart';
import '../../support/tap_target_guidelines.dart';

/// #5386: choosing the name people see in chat, in Settings.
void main() {
  const row = ValueKey('settings_chat_nickname');
  const field = ValueKey('name_dialog_field');
  const save = ValueKey('name_dialog_submit');

  Future<FakeChatNicknames> pump(
    WidgetTester tester,
    Map<int, String>? nicknames, {
    Size size = narrowViewport,
  }) async {
    final quark = FakeChatNicknames(nicknames);
    addTearDown(quark.dispose);
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ChatNicknameSettingSection(controller: quark.controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return quark;
  }

  for (final size in const [narrowViewport, wideViewport]) {
    testWidgets('chooses a nickname, told it is not encrypted, at $size', (
      tester,
    ) async {
      final quark = await pump(tester, const {}, size: size);
      expect(find.text('Choose a nickname'), findsOneWidget);
      expect(find.textContaining('unencrypted'), findsOneWidget);
      await expectTapTargetGuidelines(tester);

      await tester.tap(find.byKey(row));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(field), 'Annie');
      await tester.pump();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();

      expect(quark.nicknames, {7: 'Annie'});
      expect(find.byKey(field), findsNothing);
      expect(find.text('Annie'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('leaving it empty goes back to the username', (tester) async {
    final quark = await pump(tester, {7: 'Annie'});
    await tester.tap(find.byKey(row));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(field), '');
    await tester.pump();
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(quark.nicknames, isEmpty);
    expect(find.text('Choose a nickname'), findsOneWidget);
  });

  testWidgets('a taken name keeps the dialog open and says so', (tester) async {
    final quark = await pump(tester, const {});
    quark.error = const ApiException(409, 'set chat nickname');
    await tester.tap(find.byKey(row));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(field), 'bob');
    await tester.pump();
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(find.text(Errors.chatNicknameTaken), findsOneWidget);
    expect(find.byKey(field), findsOneWidget);
  });

  testWidgets('a Quark without nicknames offers none', (tester) async {
    await pump(tester, null);
    expect(find.byKey(row), findsNothing);
  });
}
