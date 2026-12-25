// cspell:ignore opds OPDS Kobo
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports(
    'OpdsSetupCreateDialog renders cleanly and meets tap target guidelines',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: OpdsSetupCreateDialog(onSubmit: (_, _) {}, onCancel: () {}),
          ),
        ),
        size: size,
      );

      expect(find.text('Add reading app'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('opds_setup_label_field')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('opds_setup_password_field')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await expectTapTargetGuidelines(tester);
    },
  );

  testWidgets('OpdsSetupCreateDialog validates fields and fires callbacks', (
    tester,
  ) async {
    String? submittedLabel;
    String? submittedPassword;
    var canceled = false;

    await pumpAt(
      tester,
      SingleChildScrollView(
        child: OpdsSetupCreateDialog(
          onSubmit: (label, password) {
            submittedLabel = label;
            submittedPassword = password;
          },
          onCancel: () => canceled = true,
        ),
      ),
    );

    final submitBtn = find.byKey(const ValueKey('opds_setup_create_submit'));
    expect(tester.widget<FilledButton>(submitBtn).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('opds_setup_label_field')),
      '  Kindle Paperwhite  ',
    );
    await tester.pump();
    expect(tester.widget<FilledButton>(submitBtn).onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('opds_setup_password_field')),
      'secret-pass',
    );
    await tester.pump();
    expect(tester.widget<FilledButton>(submitBtn).onPressed, isNotNull);

    await tester.tap(submitBtn);
    await tester.pump();
    expect(submittedLabel, 'Kindle Paperwhite');
    expect(submittedPassword, 'secret-pass');

    await tester.tap(find.byKey(const ValueKey('opds_setup_create_cancel')));
    await tester.pump();
    expect(canceled, isTrue);
  });

  testWidgets('OpdsSetupCreateDialog shows error and working loader', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: OpdsSetupCreateDialog(
          isWorking: true,
          error: 'That password is incorrect.',
          onSubmit: (_, _) {},
          onCancel: () {},
        ),
      ),
    );

    expect(
      find.byKey(const ValueKey('opds_setup_create_error')),
      findsOneWidget,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(
            find.byKey(const ValueKey('opds_setup_create_cancel')),
          )
          .onPressed,
      isNull,
    );
  });

  testBothViewports(
    'OpdsSetupCreateDialog with music copy uses music words and keys',
    (tester, size) async {
      String? submittedLabel;
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: OpdsSetupCreateDialog(
              copy: DeviceAppCopy.musicApps,
              onSubmit: (label, _) => submittedLabel = label,
              onCancel: () {},
            ),
          ),
        ),
        size: size,
      );

      expect(find.text('Add music app'), findsOneWidget);
      expect(find.textContaining('only opens your music'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('opds_setup_label_field')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const ValueKey('music_apps_label_field')),
        ' My phone ',
      );
      await tester.enterText(
        find.byKey(const ValueKey('music_apps_password_field')),
        'quark-password',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('music_apps_create_submit')));
      expect(submittedLabel, 'My phone');
      expect(tester.takeException(), isNull);
    },
  );
}
