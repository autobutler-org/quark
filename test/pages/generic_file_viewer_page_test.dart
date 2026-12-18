import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/document_properties_mixin.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/pages/generic_file_viewer_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// The generic file viewer page's embedded document properties details rows
/// for supported office files (including `.odp`) and zero-call guard for
/// non-office files (#3275).
void main() {
  FileNode makeNode(String path, {String serial = '', int size = 4096}) {
    final name = path.split('/').last;
    return FileNode(
      name: name,
      size: size,
      isDir: false,
      deviceName: '',
      devicePath: '',
      deviceSerial: serial,
      dirPath: path,
    );
  }

  Future<void> pumpGeneric(
    WidgetTester tester, {
    required FileNode node,
    required LoadDocumentPropertiesFn loadProperties,
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        home: GenericFileViewerPage(
          node: node,
          onClose: () {},
          loadProperties: loadProperties,
        ),
      ),
    );
  }

  for (final (label, size) in [
    ('a phone', const Size(360, 640)),
    ('a desktop', const Size(1280, 800)),
  ]) {
    testWidgets('shows ODF properties for .odp on $label', (tester) async {
      final calls = <(String, String?)>[];
      await pumpGeneric(
        tester,
        size: size,
        node: makeNode('talks/roadmap.odp', serial: 'usb1'),
        loadProperties: (path, {serial}) async {
          calls.add((path, serial));
          return const DocumentProperties(
            title: '2026 Roadmap',
            author: 'Ada Lovelace',
            slides: 14,
            application: 'LibreOffice Impress',
            countsSource: 'saved',
          );
        },
      );
      await tester.pumpAndSettle();

      expect(calls, [('talks/roadmap.odp', 'usb1')]);
      expect(
        tester.widget<QuarkFileIcon>(find.byType(QuarkFileIcon)).kind,
        QuarkFileKind.presentation,
      );
      expect(find.textContaining('ODP file'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('generic_file_viewer_properties')),
        findsOneWidget,
      );
      expect(find.text('2026 Roadmap'), findsOneWidget);
      expect(find.text('Ada Lovelace'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('document_property_slides')),
          matching: find.text('14'),
        ),
        findsOneWidget,
      );
      expect(
        find.text('Counts as last saved in LibreOffice Impress.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('shows loading, error copy, and Retry for office files', (
    tester,
  ) async {
    final pending = Completer<DocumentProperties>();
    var attempts = 0;
    await pumpGeneric(
      tester,
      node: makeNode('sheets/ledger.ods'),
      loadProperties: (path, {serial}) {
        attempts++;
        if (attempts == 1) return pending.future;
        return Future.value(
          const DocumentProperties(
            title: 'Ledger',
            sheets: 3,
            application: 'LibreOffice Calc',
            countsSource: 'saved',
          ),
        );
      },
    );
    await tester.pump();

    expect(find.byType(QuarkLoader), findsOneWidget);

    pending.completeError(Exception('GET /previews/properties: boom'));
    await tester.pumpAndSettle();

    expect(
      find.text(Errors.message(Exception('boom'), 'load the properties')),
      findsOneWidget,
    );
    expect(find.textContaining('boom'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('document_properties_retry')));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('Ledger'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('document_property_sheets')),
        matching: find.text('3'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('hides the properties card when an office file carries no '
      'metadata', (tester) async {
    await pumpGeneric(
      tester,
      node: makeNode('templates/blank.dotx'),
      loadProperties: (path, {serial}) async =>
          const DocumentProperties(countsSource: 'saved'),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('generic_file_viewer_properties')),
      findsNothing,
    );
  });

  testWidgets('non-office files make zero properties requests', (tester) async {
    for (final path in [
      'archive/disk.iso',
      'data/blob.bin',
      'photos/shot.png',
      'legacy/old.ppt',
      'legacy/old.xls',
    ]) {
      var calls = 0;
      await pumpGeneric(
        tester,
        node: makeNode(path),
        loadProperties: (p, {serial}) async {
          calls++;
          return const DocumentProperties(title: 'Should never load');
        },
      );
      await tester.pumpAndSettle();

      expect(calls, 0, reason: path);
      expect(
        find.byKey(const ValueKey('generic_file_viewer_properties')),
        findsNothing,
        reason: path,
      );
    }
  });
}
