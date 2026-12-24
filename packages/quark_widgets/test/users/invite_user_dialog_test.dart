import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('submits a valid username and apps selection', (
    tester,
    size,
  ) async {
    final submitted = <InviteUserInput>[];
    var canceled = false;

    await pumpAt(
      tester,
      InviteUserDialog(
        onSubmit: submitted.add,
        onCancel: () => canceled = true,
      ),
      size: size,
    );

    await tester.enterText(
      find.byKey(const ValueKey('invite_user_username')),
      'grandma',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('invite_user_submit')),
    );
    await tester.tap(find.byKey(const ValueKey('invite_user_submit')));
    await tester.pump();

    expect(submitted, hasLength(1));
    expect(submitted.single.username, 'grandma');
    expect(submitted.single.apps, GrantableApp.all);
    expect(submitted.single.landingApp, isNull);
    expect(canceled, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refuses invalid usernames and shows caller errors', (
    tester,
  ) async {
    final submitted = <InviteUserInput>[];

    await pumpAt(
      tester,
      InviteUserDialog(
        error: 'That username is taken.',
        onSubmit: submitted.add,
        onCancel: () {},
      ),
      size: narrowViewport,
    );

    expect(find.text('That username is taken.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('invite_user_username')),
      'Grandma!',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('invite_user_submit')),
    );
    await tester.tap(find.byKey(const ValueKey('invite_user_submit')));
    await tester.pump();

    expect(submitted, isEmpty);
    expect(
      find.textContaining('Use up to 32 lowercase letters'),
      findsOneWidget,
    );
  });
}
