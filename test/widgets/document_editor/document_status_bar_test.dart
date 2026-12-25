import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/document_save.dart';
import 'package:quark/widgets/document_editor/document_status_bar.dart';
import 'package:quark/widgets/document_editor/document_status_item.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/geist.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

// #2602: the status bar's colors come from the theme's tokens. It used to
// paint "Unsaved" and "Saved" with literal amber and green, which a theme
// cannot move to a contrast-safe shade, and its labels with onSurface at
// half alpha, under 4.5:1. Each theme here moves the tokens off their
// defaults, so a literal color cannot pass by matching one.
void main() {
  setUpAll(loadGeist);

  const warning = Color(0xFF9A3412);
  const success = Color(0xFF166534);
  const muted = Color(0xFF52525B);

  Future<void> pumpBar(
    WidgetTester tester, {
    required QuarkTokens tokens,
    required Brightness brightness,
    bool isReadOnly = false,
    DocumentSaveStatus saveStatus = DocumentSaveStatus.saved,
    String? saveProblem,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(tokens, brightness),
        home: Scaffold(
          body: DocumentStatusBar(
            darkPage: false,
            onToggleDarkPage: () {},
            wordCount: 12,
            isReadOnly: isReadOnly,
            saveStatus: saveStatus,
            saveProblem: saveProblem,
          ),
        ),
      ),
    );
  }

  Color? iconColor(WidgetTester tester, String label) => tester
      .widget<DocumentStatusItem>(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(DocumentStatusItem),
        ),
      )
      .color;

  Color? labelColor(WidgetTester tester, String label) =>
      tester.widget<Text>(find.text(label)).style?.color;

  for (final (name, base, brightness) in [
    ('dark', QuarkTokens.dark, Brightness.dark),
    ('light', QuarkTokens.light, Brightness.light),
  ]) {
    final tokens = base.copyWith(
      warning: warning,
      success: success,
      mutedForeground: muted,
    );

    group('$name theme', () {
      testWidgets('Unsaved is tinted with the warning token', (tester) async {
        await pumpBar(
          tester,
          tokens: tokens,
          brightness: brightness,
          saveStatus: DocumentSaveStatus.unsaved,
        );

        expect(iconColor(tester, 'Unsaved'), warning);
      });

      testWidgets('Saved is tinted with the success token', (tester) async {
        await pumpBar(tester, tokens: tokens, brightness: brightness);

        expect(iconColor(tester, 'Saved'), success);
      });

      testWidgets('labels and neutral icons use the muted token', (
        tester,
      ) async {
        await pumpBar(
          tester,
          tokens: tokens,
          brightness: brightness,
          isReadOnly: true,
        );

        for (final label in ['12 words', 'Private', 'Read-only']) {
          expect(labelColor(tester, label), muted);
          expect(iconColor(tester, label), muted);
        }
      });
    });
  }

  // #5389: a save that did not land stays on show, says why, and is announced.
  for (final (status, label) in [
    (DocumentSaveStatus.waiting, 'Waiting for Quark'),
    (DocumentSaveStatus.failed, "Couldn't save"),
    (DocumentSaveStatus.changed, 'Changed elsewhere'),
    (DocumentSaveStatus.missing, 'Document is gone'),
  ]) {
    for (final size in [const Size(360, 640), const Size(1280, 800)]) {
      testWidgets('$label shows in full with its reason at ${size.width}', (
        tester,
      ) async {
        setViewport(tester, size);
        final handle = tester.ensureSemantics();
        await pumpBar(
          tester,
          tokens: QuarkTokens.dark,
          brightness: Brightness.dark,
          isReadOnly: true,
          saveStatus: status,
          saveProblem: 'The reason.',
        );

        expect(find.text('Read-only'), findsNothing);
        expect(
          tester
              .renderObject<RenderParagraph>(find.text(label))
              .didExceedMaxLines,
          isFalse,
        );
        expect(
          tester.getSemantics(
            find.byKey(const ValueKey('document_save_status')),
          ),
          isSemantics(label: label, tooltip: 'The reason.', isLiveRegion: true),
        );
        handle.dispose();
      });
    }
  }

  testWidgets('everyday states are readable but not announced', (tester) async {
    final handle = tester.ensureSemantics();
    for (final status in [
      DocumentSaveStatus.saved,
      DocumentSaveStatus.saving,
      DocumentSaveStatus.unsaved,
    ]) {
      await pumpBar(
        tester,
        tokens: QuarkTokens.dark,
        brightness: Brightness.dark,
        saveStatus: status,
      );
      expect(
        tester.getSemantics(find.byKey(const ValueKey('document_save_status'))),
        isSemantics(label: status.label, isLiveRegion: false),
      );
    }
    handle.dispose();
  });

  // #2605: the page brightness toggle shrink-wrapped to a 24px target, and
  // on a phone the bar already overflowed its width.
  for (final (label, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('the page brightness toggle is a 48dp target ($label)', (
      tester,
    ) async {
      setViewport(tester, size);
      await pumpBar(
        tester,
        tokens: QuarkTokens.dark,
        brightness: Brightness.dark,
      );

      expect(
        tester.getSize(find.byType(IconButton)),
        const Size.square(kMinInteractiveDimension),
      );
      final handle = tester.ensureSemantics();
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      handle.dispose();
    });
  }
}
