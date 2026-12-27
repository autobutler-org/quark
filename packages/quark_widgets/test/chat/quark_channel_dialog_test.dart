import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Naming a chat channel and giving it a topic (#2422): the name is required
/// and leaves trimmed with the topic, and a refusal shows in the open dialog.
void main() {
  Future<List<(String, String)>> pumpDialog(
    WidgetTester tester, {
    Size size = wideViewport,
    String initialName = '',
    String initialTopic = '',
    bool isSubmitting = false,
    String? error,
  }) async {
    final submitted = <(String, String)>[];
    await pumpAt(
      tester,
      QuarkChannelDialog(
        title: 'New channel',
        submitLabel: 'Create',
        initialName: initialName,
        initialTopic: initialTopic,
        nameMaxLength: 64,
        topicMaxLength: 512,
        isSubmitting: isSubmitting,
        error: error,
        onSubmit: (name, topic) => submitted.add((name, topic)),
        onCancel: () {},
      ),
      size: size,
    );
    return submitted;
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  testBothViewports('hands back the name and topic trimmed', (
    tester,
    size,
  ) async {
    final submitted = await pumpDialog(tester, size: size);

    await tester.enterText(key('channel_dialog_name'), '  design ');
    await tester.enterText(key('channel_dialog_topic'), ' Mockups ');
    await tester.pump();
    await tester.tap(key('channel_dialog_submit'));

    expect(submitted, [('design', 'Mockups')]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('never submits without a name', (tester) async {
    final submitted = await pumpDialog(tester);

    await tester.enterText(key('channel_dialog_topic'), 'Mockups');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(key('channel_dialog_submit')).onPressed,
      isNull,
    );
    expect(submitted, isEmpty);
  });

  testBothViewports(
    'starts from the channel for an edit, and shows a refusal',
    (tester, size) async {
      await pumpDialog(
        tester,
        size: size,
        initialName: 'design',
        initialTopic: 'Mockups',
        error: 'A channel with that name already exists. Pick another name.',
      );

      expect(find.text('design'), findsOneWidget);
      expect(find.text('Mockups'), findsOneWidget);
      expect(
        find.text(
          'A channel with that name already exists. Pick another name.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('disables both buttons while saving', (tester) async {
    await pumpDialog(tester, initialName: 'design', isSubmitting: true);

    expect(
      tester.widget<FilledButton>(key('channel_dialog_submit')).onPressed,
      isNull,
    );
    expect(
      tester.widget<TextButton>(key('channel_dialog_cancel')).onPressed,
      isNull,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  // #2501: a new channel was private with no say in it and no word why.
  group('who can see it', () {
    Future<List<ChatChannelAudience>> pumpChoice(
      WidgetTester tester, {
      Size size = wideViewport,
      ChatChannelAudience audience = ChatChannelAudience.private,
    }) async {
      final changes = <ChatChannelAudience>[];
      await pumpAt(
        tester,
        QuarkChannelDialog(
          title: 'New channel',
          submitLabel: 'Create',
          audience: audience,
          onAudienceChanged: changes.add,
          onSubmit: (_, _) {},
          onCancel: () {},
        ),
        size: size,
      );
      return changes;
    }

    testBothViewports('offers each audience, saying what each means', (
      tester,
      size,
    ) async {
      final changes = await pumpChoice(tester, size: size);

      expect(key('channel_dialog_private'), findsOneWidget);
      expect(key('channel_dialog_public'), findsOneWidget);
      expect(find.textContaining('Only people you add'), findsOneWidget);
      expect(find.textContaining('can read and post in it'), findsOneWidget);
      expect(
        tester
            .widget<Semantics>(
              find
                  .descendant(
                    of: key('channel_dialog_private'),
                    matching: find.byType(Semantics),
                  )
                  .first,
            )
            .properties
            .selected,
        isTrue,
      );

      await tester.ensureVisible(key('channel_dialog_public'));
      await tester.tap(key('channel_dialog_public'));
      expect(find.textContaining('can read it and react'), findsOneWidget);
      await tester.ensureVisible(key('channel_dialog_noticeboard'));
      await tester.tap(key('channel_dialog_noticeboard'));
      expect(changes, [
        ChatChannelAudience.everyone,
        ChatChannelAudience.noticeboard,
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('picks private back from everyone', (tester) async {
      final changes = await pumpChoice(
        tester,
        audience: ChatChannelAudience.everyone,
      );

      await tester.tap(key('channel_dialog_private'));
      expect(changes, [ChatChannelAudience.private]);
    });

    testWidgets('an edit without the callback offers no choice', (
      tester,
    ) async {
      await pumpDialog(tester, initialName: 'design');

      expect(key('channel_dialog_private'), findsNothing);
      expect(key('channel_dialog_public'), findsNothing);
      expect(key('channel_dialog_noticeboard'), findsNothing);
    });
  });

  // #2949: a new channel can be made anonymous, and an edit can't change it.
  group('anonymous', () {
    testBothViewports('a switch says what it means and reports a flip', (
      tester,
      size,
    ) async {
      final changes = <bool>[];
      await pumpAt(
        tester,
        QuarkChannelDialog(
          title: 'New channel',
          submitLabel: 'Create',
          onAnonymousChanged: changes.add,
          onSubmit: (_, _) {},
          onCancel: () {},
        ),
        size: size,
      );

      expect(find.textContaining('only by an alias'), findsOneWidget);
      await tester.ensureVisible(key('channel_dialog_anonymous'));
      await tester.tap(key('channel_dialog_anonymous'));
      expect(changes, [true]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an edit without the callback offers no switch', (
      tester,
    ) async {
      await pumpDialog(tester, initialName: 'design');

      expect(key('channel_dialog_anonymous'), findsNothing);
    });
  });

  // #4434: an edit sets the channel's slow mode from a menu.
  group('slow mode', () {
    testBothViewports('the menu reports the slow mode picked', (
      tester,
      size,
    ) async {
      final changes = <int>[];
      await pumpAt(
        tester,
        QuarkChannelDialog(
          title: 'Edit #design',
          submitLabel: 'Save',
          initialName: 'design',
          slowModeSeconds: 10,
          onSlowModeChanged: changes.add,
          onSubmit: (_, _) {},
          onCancel: () {},
        ),
        size: size,
      );

      expect(find.text('One message every 10 seconds'), findsOneWidget);
      expect(find.textContaining('are exempt'), findsOneWidget);
      await tester.ensureVisible(key('channel_dialog_slow_mode'));
      await tester.tap(key('channel_dialog_slow_mode'));
      await tester.pumpAndSettle();
      await tester.tap(key('channel_dialog_slow_mode_300').last);
      await tester.pumpAndSettle();
      expect(changes, [300]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a value the menu lacks is still offered', (tester) async {
      await pumpAt(
        tester,
        QuarkChannelDialog(
          title: 'Edit #design',
          submitLabel: 'Save',
          slowModeSeconds: 45,
          onSlowModeChanged: (_) {},
          onSubmit: (_, _) {},
          onCancel: () {},
        ),
      );

      expect(find.text('One message every 45 seconds'), findsOneWidget);
    });

    testWidgets('without the callback there is no menu', (tester) async {
      await pumpDialog(tester, initialName: 'design');

      expect(key('channel_dialog_slow_mode'), findsNothing);
    });

    test('labels say how often a member may post', () {
      expect(QuarkChannelDialog.slowModeLabel(0), 'Off');
      expect(
        QuarkChannelDialog.slowModeLabel(5),
        'One message every 5 seconds',
      );
      expect(QuarkChannelDialog.slowModeLabel(60), 'One message every minute');
      expect(
        QuarkChannelDialog.slowModeLabel(900),
        'One message every 15 minutes',
      );
      expect(
        QuarkChannelDialog.slowModeLabel(21600),
        'One message every 6 hours',
      );
    });
  });

  // #4426: an edit can hide a channel's history from new members.
  group('history', () {
    testBothViewports(
      'a switch says what each answer means and reports a flip',
      (tester, size) async {
        final changes = <bool>[];
        Future<void> pump(bool show) => pumpAt(
          tester,
          QuarkChannelDialog(
            title: 'Edit #design',
            submitLabel: 'Save',
            initialName: 'design',
            showHistory: show,
            onShowHistoryChanged: changes.add,
            onSubmit: (_, _) {},
            onCancel: () {},
          ),
          size: size,
        );

        await pump(true);
        expect(find.textContaining('before they joined'), findsOneWidget);
        await tester.ensureVisible(key('channel_dialog_history'));
        await tester.tap(key('channel_dialog_history'));
        expect(changes, [false]);

        await pump(false);
        expect(find.textContaining('only what is sent after'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('a new channel without the callback offers no switch', (
      tester,
    ) async {
      await pumpDialog(tester);

      expect(key('channel_dialog_history'), findsNothing);
    });
  });
}
