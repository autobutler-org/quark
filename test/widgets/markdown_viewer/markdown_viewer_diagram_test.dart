import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/markdown_viewer_config.dart';
import 'package:quark/widgets/markdown_viewer/markdown_viewer_diagram.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A Mermaid block in the Markdown viewer (#4523): drawn at the height the
/// page reports, and its source, with a note saying why, whenever it is not.
void main() {
  const fallback = Text('the source', key: ValueKey('fallback'));
  const source = 'flowchart LR\n  A --> B';

  /// What the fake frame was handed, and the callbacks to answer it with.
  late List<Map<String, Object>> requests;
  late ValueChanged<double> reportHeight;
  late VoidCallback reportError;

  Widget frame(
    Map<String, Object> request,
    ValueChanged<double> onHeight,
    VoidCallback onError,
  ) {
    requests.add(request);
    reportHeight = onHeight;
    reportError = onError;
    return const ColoredBox(key: ValueKey('frame'), color: Color(0xFF00FF00));
  }

  setUp(() => requests = []);

  Future<void> pumpDiagram(
    WidgetTester tester, {
    String diagram = source,
    Size size = const Size(360, 640),
    MermaidFrameBuilder? builder,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.light),
          Brightness.light,
        ),
        home: Scaffold(
          body: ListView(
            children: [
              MarkdownViewerDiagram(
                source: diagram,
                fallback: fallback,
                frameBuilder: builder ?? frame,
              ),
            ],
          ),
        ),
      ),
    );
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('holds a place, then takes the height the page reports at '
        '${size.width}', (tester) async {
      await pumpDiagram(tester, size: size);
      final diagram = find.byKey(const ValueKey('markdown_viewer_diagram'));
      expect(tester.getSize(diagram).height, 160);
      expect(tester.getSize(diagram).width, size.width);
      expect(find.byType(QuarkLoader), findsOneWidget);
      expect(find.byKey(const ValueKey('fallback')), findsNothing);
      expect(requests.single['source'], source);

      reportHeight(420);
      await tester.pump();
      expect(tester.getSize(diagram).height, 420);
      expect(find.byType(QuarkLoader), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('shows the source and why when Mermaid cannot draw it', (
    tester,
  ) async {
    await pumpDiagram(tester);
    reportError();
    await tester.pump();
    expect(find.byKey(const ValueKey('frame')), findsNothing);
    expect(find.byKey(const ValueKey('fallback')), findsOneWidget);
    expect(find.text(Errors.diagramNotDrawn), findsOneWidget);
  });

  testWidgets('shows the source when the page never reports', (tester) async {
    await pumpDiagram(tester);
    await tester.pump(
      MarkdownViewerConfig.diagramTimeout - const Duration(seconds: 1),
    );
    expect(find.byKey(const ValueKey('frame')), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('fallback')), findsOneWidget);
    expect(find.text(Errors.diagramNotDrawn), findsOneWidget);
  });

  testWidgets('a drawn diagram does not time out', (tester) async {
    await pumpDiagram(tester);
    reportHeight(200);
    await tester.pump(MarkdownViewerConfig.diagramTimeout * 2);
    expect(find.byKey(const ValueKey('frame')), findsOneWidget);
    expect(find.byKey(const ValueKey('fallback')), findsNothing);
  });

  testWidgets('never draws a diagram longer than the cap', (tester) async {
    await pumpDiagram(
      tester,
      diagram: 'a' * (MarkdownViewerConfig.maxDiagramLength + 1),
    );
    expect(requests, isEmpty);
    expect(find.byKey(const ValueKey('fallback')), findsOneWidget);
    expect(find.text(Errors.diagramTooLarge), findsOneWidget);
  });

  testWidgets('a desktop build without a web view shows the source alone', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.pumpWidget(
        const MaterialApp(
          home: MarkdownViewerDiagram(source: source, fallback: fallback),
        ),
      );
      expect(find.byKey(const ValueKey('fallback')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('markdown_viewer_diagram_note')),
        findsNothing,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a new source draws afresh', (tester) async {
    await pumpDiagram(tester);
    reportError();
    await tester.pump();
    await pumpDiagram(tester, diagram: 'pie\n  "A": 1');
    expect(find.byKey(const ValueKey('frame')), findsOneWidget);
    expect(requests.last['source'], 'pie\n  "A": 1');
  });
}
