import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/settings/reset_quark_dialog.dart';
import 'package:quark/widgets/settings/settings_updates_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/text_scale.dart';

/// #2792, #2605, #2606: the Updates tab notes that updates are managed by
/// NixOS, survives 200% text, and at both text sizes every control on it, the
/// release notes link included, is a 48dp target a screen reader can name.
///
/// #4151: Reset this Quark lives at the end of the tab, for admins only,
/// rather than beside Delete account. #4152: the tab is System's Maintenance
/// now: Updates, Keep it running, Beta features, then the reset.
void main() {
  const maintenance = ValueKey('settings_maintenance');
  const reset = ValueKey('settings_reset_quark');

  Future<void> pumpTab(
    WidgetTester tester, {
    bool isAdmin = true,
    Widget? betaFeatures,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: updatesTab(isAdmin: isAdmin, betaFeatures: betaFeatures),
        ),
      ),
    );
    await tester.pump();
  }

  for (final (name, size) in [
    ('narrow', narrowViewport),
    ('wide', wideViewport),
  ]) {
    testWidgets('an admin finds the reset last, after the betas ($name)', (
      tester,
    ) async {
      // Tall, so the whole list is built and its order can be read.
      setViewport(tester, Size(size.width, 2400));
      await pumpTab(tester, betaFeatures: const Text('beta switches'));

      expect(find.text('Updates'), findsOneWidget);
      expect(find.text('Keep it running'), findsOneWidget);
      expect(find.text('Beta features'), findsOneWidget);
      // #3283: a rescan of the music library is maintenance too.
      expect(
        find.descendant(
          of: find.byKey(maintenance),
          matching: find.byKey(const ValueKey('rescan_music_button')),
        ),
        findsOneWidget,
      );
      double top(Finder finder) => tester.getTopLeft(finder).dy;
      expect(
        top(find.text('Keep it running')),
        greaterThan(top(find.text('Updates'))),
      );
      expect(
        top(find.text('Beta features')),
        greaterThan(top(find.byKey(const ValueKey('rescan_music_button')))),
      );
      expect(
        top(find.byKey(reset)),
        greaterThan(top(find.text('beta switches'))),
      );
      expect(
        find.ancestor(
          of: find.byKey(reset),
          matching: find.byKey(const ValueKey('reset_quark_box')),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a member gets no reset, upkeep or betas', (tester) async {
    await pumpTab(
      tester,
      isAdmin: false,
      betaFeatures: const Text('beta switches'),
    );
    expect(find.text('beta switches'), findsNothing);

    expect(find.byKey(maintenance), findsNothing);
    expect(find.byKey(reset), findsNothing);
    expect(find.text('Reset this Quark'), findsNothing);
    expect(find.byKey(const ValueKey('rescan_music_button')), findsNothing);
  });

  // #2479: the entry names the box in the dialog that decides about attached
  // drives, and the dialog asks for the password before anything is sent.
  testWidgets('the reset names its drives control and asks for a password', (
    tester,
  ) async {
    setViewport(tester, wideViewport);
    await pumpTab(tester);

    expect(
      find.descendant(
        of: find.byKey(reset),
        matching: find.textContaining('“$kResetQuarkDevicesLabel”'),
      ),
      findsOneWidget,
    );

    await tester.ensureVisible(find.byKey(reset));
    // The scroll lands on the next frame; Maintenance is taller than the
    // viewport since the offline map joined it (#4278).
    await tester.pump();
    await tester.tap(find.byKey(reset));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      find.descendant(
        of: find.byKey(const ValueKey('reset_quark_devices')),
        matching: find.text(kResetQuarkDevicesLabel),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('reset_quark_password_field')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('reset_quark_submit')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('says updates are managed by NixOS and offers no switch', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(body: updatesTab()),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('updates_managed_note')), findsOneWidget);
    expect(find.textContaining('NixOS'), findsOneWidget);
    expect(find.byType(Switch), findsNothing);
    expect(find.textContaining('Automatic updates'), findsNothing);
    expect(find.text('Start update'), findsNothing);
  });

  testLargeText('the tab lays out', (tester, _) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(body: updatesTab()),
      ),
    );
    await tester.pump();

    expect(find.text("What's in this release"), findsOneWidget);
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  // #2605: the release notes link was a Size.zero, shrink-wrapped target.
  for (final (name, size) in [
    ('narrow', narrowViewport),
    ('wide', wideViewport),
  ]) {
    testWidgets('every control is a 48dp target ($name)', (tester) async {
      setViewport(tester, size);
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(body: updatesTab()),
        ),
      );

      final link = find.ancestor(
        of: find.text("What's in this release"),
        matching: find.byWidgetPredicate((w) => w is TextButton),
      );
      expect(
        tester.getSize(link).height,
        greaterThanOrEqualTo(kMinInteractiveDimension),
      );
      await expectTapTargetGuidelines(tester);
    });
  }

  // #2954: zero padding drew the focus ring at the icon's and the label's
  // edges. The ring needs an inset, and the resting text still lines up with
  // the version above it.
  for (final MapEntry(key: name, value: size) in largeTextViewports.entries) {
    testWidgets('the focused release notes link has room inside its ring '
        '($name)', (tester) async {
      setViewport(tester, size);
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
          home: Scaffold(body: updatesTab()),
        ),
      );
      final link = find.ancestor(
        of: find.text("What's in this release"),
        matching: find.byWidgetPredicate((w) => w is TextButton),
      );
      Focus.of(
        tester.element(find.text("What's in this release")),
      ).requestFocus();
      await tester.pump();

      final button = tester.getRect(link);
      final icon = tester.getRect(
        find.descendant(of: link, matching: find.byType(Icon)),
      );
      final label = tester.getRect(find.text("What's in this release"));
      final version = tester.getRect(find.text('v1.42.0'));
      final inset = QuarkTokens.dark.spacingSm;

      expect(icon.left - button.left, greaterThanOrEqualTo(inset));
      expect(button.right - label.right, greaterThanOrEqualTo(inset));
      expect(icon.left, moreOrLessEquals(version.left));
      expect(tester.takeException(), isNull);
    });
  }
}

/// The tab with release notes for the installed version.
SettingsUpdatesTab updatesTab({bool isAdmin = true, Widget? betaFeatures}) =>
    SettingsUpdatesTab(
      betaFeatures: betaFeatures,
      hasHost: true,
      isAdmin: isAdmin,
      disconnected: false,
      installedVersion: 'v1.42.0',
      installedReleaseUrl: 'https://example.com/releases/v1.42.0',
      isLoadingVersion: false,
      versionError: null,
      onOpenReleaseNotes: (_) {},
    );
