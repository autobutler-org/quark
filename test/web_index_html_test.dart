import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Flutter parks a hidden `<textarea>` over the canvas to drive text input and
/// keeps it invisible with `color: transparent`. Firefox will not paint
/// selected text in a color it considers invisible: it inverts that transparent
/// to opaque white, so selecting anything in the document editor draws the
/// textarea's own copy of the text on top of the canvas — doubled, and wrapped
/// differently because the textarea falls back to another font (#1747).
///
/// Naming both selection colors stops the substitution. Only `web/index.html`
/// can say it — the element belongs to the engine, not to any widget — so this
/// guards the rule against a well-meaning cleanup.
void main() {
  String flattened() =>
      File('web/index.html').readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

  test('index.html keeps the hidden text input transparent while selected', () {
    expect(
      flattened(),
      contains(
        '.flt-text-editing::selection '
        '{ background-color: transparent; color: transparent; }',
      ),
    );
  });

  /// #2599: a bare `<html>` left screen readers guessing the language to read
  /// the page in (WCAG 3.1.1).
  group('screen readers', () {
    test('are told the page language', () {
      expect(flattened(), contains('<html lang="en">'));
    });

    // Turning the semantics tree on at startup stopped typing in Docs and
    // Slides on web (#3743). main() loads settings and starts controllers
    // before runApp, so it cannot run under a test; this guards the call
    // against coming back for release builds. Audit builds pass
    // FLIGHTHOUSE_SEMANTICS, because Lighthouse and axe read the DOM and see
    // nothing without the tree.
    test('do not get the semantics tree forced on at startup', () {
      final main = File('lib/main.dart').readAsStringSync();

      expect('ensureSemantics()'.allMatches(main), hasLength(1));
      expect(
        main,
        contains(
          "if (kIsWeb && const bool.fromEnvironment('FLIGHTHOUSE_SEMANTICS')) {\n"
          '    SemanticsBinding.instance.ensureSemantics();\n'
          '  }',
        ),
      );
    });
  });

  /// #2019: a cold load spent seconds on a blank white viewport before the
  /// bundle started. The splash is plain markup in the document because it
  /// has to paint before any Dart has run — nothing in `lib/` can put it
  /// there, so this is where the rules live.
  group('the first-paint splash', () {
    test('is in the document, not fetched', () {
      final html = flattened();

      expect(html, contains('id="quark-splash"'));
      expect(html, contains('Starting your Quark…'));
      // Every request has to land before it shows, which is the problem the
      // splash is here to solve. The logo is its one request, and it is the
      // PWA icon already in the build (#2235) — no other image, no web font.
      expect('<img'.allMatches(html), hasLength(1));
      expect(html, contains('<img src="icons/Icon-192.png"'));
    });

    String hex(Color color) =>
        '#${(color.toARGB32() & 0x00FFFFFF).toRadixString(16).padLeft(6, '0')}';

    test('paints the Quark background before the canvas exists', () {
      final html = flattened();

      expect(
        html,
        contains('--quark-background: ${hex(QuarkTokens.dark.background)};'),
      );
      expect(html, contains('@media (prefers-color-scheme: light)'));
      expect(html, contains('background-color: var(--quark-background);'));
    });

    /// The spinner copies `QuarkTokens.light.primary` and
    /// `QuarkTokens.dark.primary`, which for classic are ink.
    test('spins in the classic accent of each mode', () {
      final html = flattened();
      final darkPrimary = hex(QuarkTokens.dark.primary);
      final lightPrimary = hex(QuarkTokens.light.primary);

      expect('--quark-primary: $darkPrimary;'.allMatches(html), hasLength(1));
      expect(
        html,
        contains('--quark-background: ${hex(QuarkTokens.light.background)};'),
      );
      expect(
        html,
        contains('--quark-foreground: ${hex(QuarkTokens.light.foreground)};'),
      );
      expect(
        html,
        contains('--quark-muted: ${hex(QuarkTokens.light.mutedForeground)};'),
      );
      expect(
        html,
        contains('--quark-border: ${hex(QuarkTokens.light.border)};'),
      );
      // Once for the saved Light theme, once for an OS in light mode.
      expect('--quark-primary: $lightPrimary;'.allMatches(html), hasLength(2));
    });

    /// #2341: the splash followed only the OS, so a user who picked Light or
    /// Dark in Settings saw the other one until Flutter painted. The choice
    /// lives in `localStorage` under shared_preferences' `flutter.` prefix,
    /// and has to be read before the splash markup is parsed.
    test('follows the saved theme before it paints', () {
      final html = flattened();
      final read = html.indexOf("localStorage.getItem(\"flutter.themeMode\")");

      expect(read, isNonNegative);
      expect(read, lessThan(html.indexOf('id="quark-splash"')));
      expect(html, contains(':root[data-theme="light"]'));
      expect(html, contains('name="theme-color"'));
    });

    test('leaves on the engine first frame, not a timer', () {
      final html = flattened();

      expect(html, contains("addEventListener(\"flutter-first-frame\""));
      expect(html, contains('splash.remove();'));
    });
  });
}
