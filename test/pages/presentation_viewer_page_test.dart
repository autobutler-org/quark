import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/document_properties_mixin.dart';
import 'package:quark/controllers/presentation_viewer_controller.dart';
import 'package:quark/controllers/slides_controller.dart';
import 'package:quark/pages/presentation_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/slides_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/layout/embedded_file_pane_scope.dart';
import 'package:quark/widgets/presentation_viewer/presentation_imported_dialog.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// The read-only presentation viewer page (#3268): slide navigation, counter,
/// wide-only thumbnail strip, speaker notes toggle, warnings notice, Present
/// handing over the loaded deck, and "Open as Quark slides".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  tearDown(AppSettings.instance.clearApps);

  final sample = Presentation(
    title: 'Quarterly Update',
    slides: [
      Slide(
        id: 's1',
        notes: 'Welcome everyone to the review.',
        elements: [
          TextBox(
            id: 't1',
            frame: ElementFrame(x: 100, y: 100, width: 1700, height: 300),
            paragraphs: [TextParagraph.plain('First slide heading')],
          ),
        ],
      ),
      Slide(
        id: 's2',
        notes: 'Highlight the savings figure.',
        elements: [
          TextBox(
            id: 't2',
            frame: ElementFrame(x: 100, y: 100, width: 1700, height: 300),
            paragraphs: [TextParagraph.plain('Second slide heading')],
          ),
        ],
      ),
    ],
  );

  const cleanImport = (
    path: 'talks/deck.qslide',
    slides: 2,
    warnings: <PowerPointImportWarning>[],
  );

  Presentation? handedToPresent;
  int? handedStartIndex;
  final importedPaths = <String>[];

  Future<GoRouter> pumpViewer(
    WidgetTester tester, {
    String filePath = 'talks/deck.pptx',
    LoadPresentationPreviewFn? loadSlides,
    ImportPowerPointFn? importPowerPoint,
    LoadDocumentPropertiesFn? readProperties,
    int warnings = 0,
    int startIndex = 0,
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    handedToPresent = null;
    handedStartIndex = null;
    importedPaths.clear();
    final controller = PresentationViewerController(
      path: filePath,
      startIndex: startIndex,
      loadSlides:
          loadSlides ??
          (path, {serial}) async =>
              (presentation: sample, warningCount: warnings),
      importPowerPoint:
          importPowerPoint ??
          (path, {serial}) async {
            importedPaths.add(path);
            return cleanImport;
          },
      readProperties:
          readProperties ??
          (path, {serial}) async => const DocumentProperties(
            title: 'Quarterly Update',
            author: 'Ada Lovelace',
            slides: 99,
            application: 'Microsoft PowerPoint',
            countsSource: 'saved',
          ),
    );
    addTearDown(controller.dispose);
    final router = GoRouter(
      initialLocation: AppRoutes.presentationViewerPath(filePath),
      routes: [
        GoRoute(
          path: '${AppRoutes.files}/:path(.*)',
          builder: (_, state) =>
              Scaffold(body: Text('folder:${state.pathParameters['path']}')),
        ),
        slidePresentRoute(
          builder: (path, serial, start, initial) {
            handedToPresent = initial;
            handedStartIndex = start;
            return Scaffold(body: Text('present:$path@${start + 1}'));
          },
        ),
        GoRoute(
          path: '${AppRoutes.slides}/:path(.*)',
          builder: (_, state) =>
              Scaffold(body: Text('editor:${state.pathParameters['path']}')),
        ),
        GoRoute(
          path: '${AppRoutes.presentationViewer}/:path(.*)',
          builder: (_, state) => PresentationViewerPage(
            filePath: state.pathParameters['path'] ?? '',
            controller: controller,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(
          QuarkThemeColor.classic.tokensFor(Brightness.dark),
          Brightness.dark,
        ),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  String location(GoRouter router) =>
      router.routeInformationProvider.value.uri.toString();

  final presentButton = find.byKey(
    const ValueKey('presentation_viewer_present'),
  );
  final openAsSlidesButton = find.byKey(
    const ValueKey('presentation_viewer_open_as_slides'),
  );
  final downloadButton = find.byKey(
    const ValueKey('presentation_viewer_download'),
  );

  for (final (label, size, expectStrip) in [
    ('a phone', const Size(360, 640), false),
    ('a desktop', const Size(1280, 800), true),
  ]) {
    testWidgets('shows the presentation cleanly on $label', (tester) async {
      await pumpViewer(tester, size: size, warnings: 2);

      expect(find.text('deck.pptx'), findsOneWidget);
      expect(find.byType(QuarkPresentationView), findsOneWidget);
      expect(find.byType(SlideCanvas), findsWidgets);
      expect(
        tester.widget<SlideCanvas>(find.byType(SlideCanvas).first).readOnly,
        isTrue,
      );
      expect(
        find.text('First slide heading', findRichText: true),
        findsWidgets,
      );
      expect(find.text('Slide 1 of 2'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('presentation_thumbnail_strip')),
        expectStrip ? findsOneWidget : findsNothing,
      );
      expect(
        find.byKey(const ValueKey('presentation_warnings_banner')),
        findsOneWidget,
      );
      expect(presentButton, findsOneWidget);
      expect(openAsSlidesButton, findsOneWidget);
      expect(downloadButton, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('steps between slides, toggles notes, and dismisses warnings', (
    tester,
  ) async {
    await pumpViewer(tester, warnings: 1);

    // Dismiss the warning notice.
    await tester.tap(
      find.byKey(const ValueKey('presentation_warnings_dismiss')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('presentation_warnings_banner')),
      findsNothing,
    );

    // Toggle speaker notes open and step to slide 2.
    await tester.tap(find.byKey(const ValueKey('presentation_notes_toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Welcome everyone to the review.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('presentation_next')));
    await tester.pumpAndSettle();
    expect(find.text('Slide 2 of 2'), findsOneWidget);
    expect(find.text('Highlight the savings figure.'), findsOneWidget);

    // Jump back via the thumbnail strip.
    await tester.tap(find.byKey(const ValueKey('presentation_thumb_0')));
    await tester.pumpAndSettle();
    expect(find.text('Slide 1 of 2'), findsOneWidget);
    expect(find.text('Welcome everyone to the review.'), findsOneWidget);
  });

  testWidgets('Present hands the loaded deck and current slide to presenter', (
    tester,
  ) async {
    await pumpViewer(tester);

    await tester.tap(find.byKey(const ValueKey('presentation_next')));
    await tester.pumpAndSettle();
    await tester.tap(presentButton);
    await tester.pumpAndSettle();

    expect(find.text('present:talks/deck.pptx@2'), findsOneWidget);
    expect(identical(handedToPresent, sample), isTrue);
    expect(handedStartIndex, 1);
  });

  testWidgets('Open as Quark slides imports and opens the .qslide', (
    tester,
  ) async {
    final router = await pumpViewer(tester);

    await tester.tap(openAsSlidesButton);
    await tester.pumpAndSettle();

    expect(importedPaths, ['talks/deck.pptx']);
    expect(find.byType(PresentationImportedDialog), findsNothing);
    expect(find.text('editor:talks/deck.qslide'), findsOneWidget);
    expect(
      Uri.parse(location(router)).queryParameters[AppRoutes.editorFromParam],
      '/presentation/talks/deck.pptx',
    );
  });

  testWidgets('views an .odp presentation and imports it as Quark slides', (
    tester,
  ) async {
    final router = await pumpViewer(
      tester,
      filePath: 'talks/roadmap.odp',
      importPowerPoint: (path, {serial}) async {
        importedPaths.add(path);
        return (
          path: 'talks/roadmap.qslide',
          slides: 2,
          warnings: const <PowerPointImportWarning>[],
        );
      },
    );

    expect(find.text('roadmap.odp'), findsOneWidget);
    expect(find.text('Slide 1 of 2'), findsOneWidget);

    await tester.tap(openAsSlidesButton);
    await tester.pumpAndSettle();

    expect(importedPaths, ['talks/roadmap.odp']);
    expect(find.text('editor:talks/roadmap.qslide'), findsOneWidget);
    expect(
      Uri.parse(location(router)).queryParameters[AppRoutes.editorFromParam],
      '/presentation/talks/roadmap.odp',
    );
  });

  testWidgets('Open as Quark slides lists warnings and lets reader choose', (
    tester,
  ) async {
    final router = await pumpViewer(
      tester,
      importPowerPoint: (path, {serial}) async => (
        path: 'talks/deck.qslide',
        slides: 2,
        warnings: const [(slide: 1, message: 'SmartArt not shown')],
      ),
    );

    await tester.tap(openAsSlidesButton);
    await tester.pumpAndSettle();

    expect(find.byType(PresentationImportedDialog), findsOneWidget);
    expect(find.text('Saved as "deck.qslide"'), findsOneWidget);
    expect(find.text('• SmartArt not shown'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('presentation_imported_later')));
    await tester.pumpAndSettle();
    expect(location(router), '/presentation/talks/deck.pptx');

    await tester.tap(openAsSlidesButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('presentation_imported_open')));
    await tester.pumpAndSettle();
    expect(find.text('editor:talks/deck.qslide'), findsOneWidget);
  });

  testWidgets('a failed import shows a plain error and stays on the viewer', (
    tester,
  ) async {
    final router = await pumpViewer(
      tester,
      importPowerPoint: (path, {serial}) async =>
          throw Exception('POST /files/import/pptx: boom'),
    );

    await tester.tap(openAsSlidesButton);
    await tester.pumpAndSettle();

    expect(
      find.text(Errors.couldNot('import the presentation')),
      findsOneWidget,
    );
    expect(find.textContaining('boom'), findsNothing);
    expect(location(router), '/presentation/talks/deck.pptx');
  });

  testWidgets('a failed load disables actions and recovers on Retry', (
    tester,
  ) async {
    var fail = true;
    await pumpViewer(
      tester,
      loadSlides: (path, {serial}) async => fail
          ? throw Exception('GET /previews/slides: boom')
          : (presentation: sample, warningCount: 0),
    );

    expect(find.text(Errors.couldNot('open the presentation')), findsOneWidget);
    expect(find.textContaining('boom'), findsNothing);
    expect(tester.widget<QuarkBarChip>(presentButton).onPressed, isNull);
    expect(tester.widget<QuarkBarChip>(openAsSlidesButton).onPressed, isNull);

    fail = false;
    await tester.tap(find.byKey(const ValueKey('presentation_view_retry')));
    await tester.pumpAndSettle();

    expect(find.text('Slide 1 of 2'), findsOneWidget);
    expect(tester.widget<QuarkBarChip>(presentButton).onPressed, isNotNull);
    expect(
      tester.widget<QuarkBarChip>(openAsSlidesButton).onPressed,
      isNotNull,
    );
  });

  testWidgets('an unreachable Quark shows the disconnected state', (
    tester,
  ) async {
    await pumpViewer(
      tester,
      loadSlides: (path, {serial}) async =>
          throw http.ClientException('Connection refused'),
    );

    expect(find.byType(QuarkDisconnectedView), findsOneWidget);
  });

  testWidgets(
    'Open as Quark slides is hidden without slides grant and updates live',
    (tester) async {
      AppSettings.instance.setApps([AppId.files]);
      await pumpViewer(tester);

      expect(openAsSlidesButton, findsNothing);
      expect(presentButton, findsOneWidget);
      expect(downloadButton, findsOneWidget);

      AppSettings.instance.setApps([AppId.files, AppId.slides]);
      await tester.pumpAndSettle();
      expect(openAsSlidesButton, findsOneWidget);
    },
  );

  testWidgets(
    'embedded in Files split view omits Scaffold and selects import',
    (tester) async {
      setViewport(tester, const Size(1280, 800));
      final selected = <(String, String)>[];
      final controller = PresentationViewerController(
        path: 'talks/deck.pptx',
        loadSlides: (path, {serial}) async =>
            (presentation: sample, warningCount: 0),
        importPowerPoint: (path, {serial}) async => cleanImport,
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.from(
            QuarkThemeColor.classic.tokensFor(Brightness.dark),
            Brightness.dark,
          ),
          home: Scaffold(
            body: EmbeddedFilePaneScope(
              isSidebarCollapsed: false,
              onToggleSidebar: () {},
              onOpenFullPage: () {},
              onDownload: () {},
              onSelectFilePath: (path, serial) => selected.add((path, serial)),
              child: PresentationViewerPage(
                filePath: 'talks/deck.pptx',
                controller: controller,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BackButton), findsNothing);
      expect(find.text('deck.pptx'), findsOneWidget);

      await tester.tap(openAsSlidesButton);
      await tester.pumpAndSettle();
      expect(selected, [('talks/deck.qslide', '')]);
    },
  );

  group('Properties sheet (#3275)', () {
    final propertiesButton = find.byKey(
      const ValueKey('presentation_viewer_properties'),
    );

    testWidgets('shows loading then merges parsed slide count over saved', (
      tester,
    ) async {
      final pending = Completer<DocumentProperties>();
      await pumpViewer(
        tester,
        readProperties: (path, {serial}) => pending.future,
      );

      expect(propertiesButton, findsOneWidget);
      expect(
        tester.widget<QuarkBarIconButton>(propertiesButton).tooltip,
        'Properties',
      );

      await tester.tap(propertiesButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.byType(QuarkDocumentProperties), findsOneWidget);
      expect(find.byType(QuarkLoader), findsOneWidget);

      pending.complete(
        const DocumentProperties(
          title: 'Quarterly Update',
          author: 'Ada Lovelace',
          slides: 99,
          application: 'Microsoft PowerPoint',
          countsSource: 'saved',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Quarterly Update'), findsOneWidget);
      expect(find.text('Ada Lovelace'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('document_property_slides')),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
      expect(find.text('99'), findsNothing);
      expect(find.text('Counts from this preview.'), findsOneWidget);
    });

    testWidgets('shows plain error copy and retries on failure', (
      tester,
    ) async {
      var attempts = 0;
      await pumpViewer(
        tester,
        readProperties: (path, {serial}) async {
          attempts++;
          if (attempts == 1) {
            throw Exception('GET /previews/properties: boom');
          }
          return const DocumentProperties(
            author: 'Ada Lovelace',
            countsSource: 'saved',
          );
        },
      );

      await tester.tap(propertiesButton);
      await tester.pumpAndSettle();

      expect(
        find.text(Errors.message(Exception('boom'), 'load the properties')),
        findsOneWidget,
      );
      expect(find.textContaining('boom'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('document_properties_retry')));
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(find.text('Ada Lovelace'), findsOneWidget);
    });
  });
}
