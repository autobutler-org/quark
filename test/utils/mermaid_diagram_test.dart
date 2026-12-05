import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/mermaid_diagram.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The request the diagram page draws, and what it says back (#4523).
void main() {
  group('mermaidRequest', () {
    test('colors the diagram from the theme, in hex', () {
      for (final brightness in Brightness.values) {
        final tokens = QuarkThemeColor.classic.tokensFor(brightness);
        final request = mermaidRequest(
          source: 'graph TD',
          tokens: tokens,
          brightness: brightness,
        );
        final variables = request['themeVariables']! as Map<String, Object>;
        String hex(Color color) =>
            '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
        expect(request['source'], 'graph TD');
        expect(request['dark'], brightness == Brightness.dark);
        expect(variables['primaryTextColor'], hex(tokens.foreground));
        expect(variables['primaryColor'], hex(tokens.card));
        expect(variables['lineColor'], hex(tokens.mutedForeground));
        for (final value in variables.values.whereType<String>()) {
          if (value.startsWith('#')) {
            expect(value, matches(RegExp(r'^#[0-9a-f]{6}$')));
          }
        }
      }
    });

    test('carries any source as a JSON string, never as code', () {
      const hostile = '</script><script>alert(1)</script>\n"); alert(2); ("';
      final request = mermaidRequest(
        source: hostile,
        tokens: QuarkThemeColor.classic.tokensFor(Brightness.light),
        brightness: Brightness.light,
      );
      final decoded = jsonDecode(jsonEncode(request)) as Map<String, Object?>;
      expect(decoded['source'], hostile);
    });
  });

  group('parseMermaidMessage', () {
    test('reads a height and a failure', () {
      expect(parseMermaidMessage('{"height":321}'), (
        height: 321.0,
        failed: false,
      ));
      expect(parseMermaidMessage('{"error":true}'), (
        height: null,
        failed: true,
      ));
    });

    test('ignores anything else', () {
      for (final message in [
        'not json',
        '42',
        '[]',
        '{"height":"tall"}',
        '{"height":-1}',
        '{"error":"yes"}',
        '{}',
      ]) {
        expect(parseMermaidMessage(message), (
          height: null,
          failed: false,
        ), reason: message);
      }
    });
  });
}
