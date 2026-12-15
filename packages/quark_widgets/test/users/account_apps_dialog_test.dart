import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// App-selection dialog used when approving a request or editing an account's
/// granted apps (#4118).
void main() {
  testBothViewports('starts from initialApps and submits updated set', (
    tester,
    size,
  ) async {
    final submitted = <Set<GrantableApp>>[];
    await pumpAt(
      tester,
      AccountAppsDialog(
        title: 'Apps for bob',
        submitLabel: 'Save',
        initialApps: const {GrantableApp.photos, GrantableApp.chat},
        onSubmit: submitted.add,
        onCancel: () {},
      ),
      size: size,
    );

    expect(find.text('Apps for bob'), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('account_apps_photos')),
          )
          .value,
      isTrue,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('account_apps_files')),
          )
          .value,
      isFalse,
    );

    final filesTile = find.byKey(const ValueKey('account_apps_files'));
    await tester.ensureVisible(filesTile);
    await tester.tap(filesTile);
    await tester.pump();

    final chatTile = find.byKey(const ValueKey('account_apps_chat'));
    await tester.ensureVisible(chatTile);
    await tester.tap(chatTile);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
    await tester.pump();

    expect(submitted, const [
      {GrantableApp.files, GrantableApp.photos},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('allows submitting an empty set', (tester) async {
    final submitted = <Set<GrantableApp>>[];
    await pumpAt(
      tester,
      AccountAppsDialog(
        title: 'Approve dee',
        submitLabel: 'Approve',
        initialApps: const {GrantableApp.chat},
        onSubmit: submitted.add,
        onCancel: () {},
      ),
    );

    final chatTile = find.byKey(const ValueKey('account_apps_chat'));
    await tester.ensureVisible(chatTile);
    await tester.tap(chatTile);
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
    await tester.pump();

    expect(submitted, const [<GrantableApp>{}]);
  });

  testWidgets('cancels through its key', (tester) async {
    var canceled = 0;
    await pumpAt(
      tester,
      AccountAppsDialog(
        title: 'Approve dee',
        submitLabel: 'Approve',
        onSubmit: (_) {},
        onCancel: () => canceled++,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('account_apps_cancel')));
    await tester.pump();

    expect(canceled, 1);
  });

  testWidgets('disables switches and buttons while submitting', (tester) async {
    var submitted = 0;
    var canceled = 0;
    await pumpAt(
      tester,
      AccountAppsDialog(
        title: 'Apps for bob',
        submitLabel: 'Save',
        isSubmitting: true,
        onSubmit: (_) => submitted++,
        onCancel: () => canceled++,
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const ValueKey('account_apps_files')),
          )
          .onChanged,
      isNull,
    );
    await tester.tap(find.byKey(const ValueKey('account_apps_submit')));
    await tester.tap(find.byKey(const ValueKey('account_apps_cancel')));
    await tester.pump();

    expect(submitted, 0);
    expect(canceled, 0);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: refusal reads in the error color', (tester) async {
      await pumpAt(
        tester,
        AccountAppsDialog(
          title: 'Apps for bob',
          submitLabel: 'Save',
          error: 'Unknown app id.',
          onSubmit: (_) {},
          onCancel: () {},
        ),
        size: narrowViewport,
        brightness: brightness,
      );

      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(find.text('Unknown app id.')).style?.color,
        tokens.error,
      );
    });
  }
}
