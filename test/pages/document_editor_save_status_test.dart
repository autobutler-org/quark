import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/pages/document_editor_page.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/geist.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #5389: a failed auto-save flashed a message for 3 seconds and nothing
/// tried again. The editor now keeps the state on show and retries.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(loadGeist);

  late int uploads;
  late Future<http.Response> Function() answer;

  setUp(() {
    uploads = 0;
    SharedPreferences.setMockInitialValues({});
    resetSharedHttpClient();
    sharedHttpClientFactory = () => MockClient((request) async {
      if (request.method != 'POST') return http.Response('', 200);
      uploads++;
      return answer();
    });
  });

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  Future<void> pumpAndEdit(WidgetTester tester, Size size) async {
    setViewport(tester, size);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const DocumentEditorPage(
            filePath: 'a long document name.qdoc',
            startInEditMode: true,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.from(QuarkTokens.light, Brightness.light),
        routerConfig: router,
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
      ),
    );
    await tester.pumpAndSettle();
    tester
        .widget<QuillEditor>(find.byType(QuillEditor))
        .controller
        .document
        .insert(0, 'x');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
  }

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('a failed auto-save waits and lands at ${size.width}', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      answer = () async => throw http.ClientException('no route');
      await pumpAndEdit(tester, size);

      final waiting = find.text('Waiting for Quark');
      expect(waiting, findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        tester.renderObject<RenderParagraph>(waiting).didExceedMaxLines,
        isFalse,
      );
      expect(tester.getSemantics(waiting), isSemantics(isLiveRegion: true));

      final failed = uploads;
      answer = () async => http.Response('', 200);
      await tester.pump(const Duration(minutes: 2));
      await tester.pumpAndSettle();
      expect(uploads, greaterThan(failed));
      expect(find.text('Saved'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a refusal stays, after Done too, at ${size.width}', (
      tester,
    ) async {
      answer = () async => http.Response('', 403);
      await pumpAndEdit(tester, size);
      expect(find.text("Couldn't save"), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);

      await tester.tap(
        find.byKey(
          ValueKey(
            size.width < 600 ? 'format_bar_done' : 'document_editor_done',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final sent = uploads;
      await tester.pump(const Duration(minutes: 2));
      expect(uploads, sent);
      expect(find.text("Couldn't save"), findsOneWidget);

      answer = () async => http.Response('', 200);
      if (size.width < 600) {
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save now'));
      } else {
        await tester.tap(find.text('Save'));
      }
      await tester.pumpAndSettle();
      expect(uploads, sent + 1);
      expect(find.text('Read-only'), findsOneWidget);
    });
  }
}
