import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/pages/slide_editor_page.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/slides/export/slide_export_button.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_file_picker_platform.dart';
import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #1172: the slide editor's bar exports the presentation as a PowerPoint
/// file, built by the Quark from the saved presentation and handed to the save
/// dialog.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const exportButton = ValueKey('slide_editor_export_pptx');

  /// Every request the editor made, as `METHOD path`, in order.
  late List<String> requests;

  /// What the export answers with.
  late http.Response Function() exportResponse;

  /// Answers every request, including the uploads that build their own
  /// client.
  late http.Client client;

  /// The desktop save dialog, and the folder its saves land in.
  late FakeFilePickerPlatform picker;
  late Directory saveDir;

  setUpAll(mockSecureStorage);

  setUp(() async {
    saveDir = Directory.systemTemp.createTempSync('export_save');
    picker = FakeFilePickerPlatform(saveDir);
    FilePickerPlatform.instance = picker;

    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.load();
    await AppSettings.instance.addHost(
      HostEntry(name: 'Test', hostAddress: 'http://localhost:8080'),
    );
    await AppSettings.instance.setSessionToken('a-token');

    requests = [];
    exportResponse = () => http.Response.bytes([1, 2, 3], 200);
    final deck = QslideCodec.encode(
      Presentation(
        title: 'Talk',
        slides: const [Slide(id: 's1')],
      ),
    );
    client = MockClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      if (request.url.path.endsWith('/export/pptx')) {
        expect(request.url.queryParameters['filePath'], 'talks/Talk.qslide');
        return exportResponse();
      }
      if (request.url.path.endsWith('/download')) {
        return http.Response(deck, 200);
      }
      return http.Response('{}', 200);
    });
    sharedHttpClientFactory = () => client;
    resetSharedHttpClient();
  });

  tearDown(() async {
    sharedHttpClientFactory = buildLocalTrustHttpClient;
    resetSharedHttpClient();
    await AppSettings.instance.setSessionToken(null);
    saveDir.deleteSync(recursive: true);
  });

  for (final (label, size) in const [
    ('narrow', Size(360, 640)),
    ('wide', Size(1280, 800)),
  ]) {
    /// The page's controller, with the real services, so a test can wait
    /// for an export to finish.
    late SlideEditorController controller;

    Future<void> pumpEditor(WidgetTester tester) async {
      setViewport(tester, size);
      controller = SlideEditorController(filePath: 'talks/Talk.qslide');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          home: SlideEditorPage(
            filePath: 'talks/Talk.qslide',
            controller: controller,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// On a phone, opens the bar's More menu and returns its Download row
    /// (#4230); null on a wide window, whose bar has the export button.
    Future<Finder?> openPhoneExport(WidgetTester tester) async {
      if (size.width >= QuarkAppBar.compactBreakpoint) return null;
      await tester.tap(find.byKey(const ValueKey('slide_editor_more')));
      await tester.pumpAndSettle();
      return find.byKey(const ValueKey('slide_more_export'));
    }

    /// Taps the export button and lets the export run to [until], then to its
    /// end. The download streams to a temp file, which takes real I/O, so the
    /// tap happens outside the fake clock.
    Future<T?> runExport<T>(
      WidgetTester tester,
      Future<T> Function() until,
    ) async {
      final phone = await openPhoneExport(tester);
      final result = await tester.runAsync(() async {
        // The save before an export uploads through a client of its own.
        await http.runWithClient(() async {
          await tester.tap(phone ?? find.byKey(exportButton));
          // A menu row acts after the frame that closes its menu.
          if (phone != null) {
            tester.binding
              ..handleBeginFrame(null)
              ..handleDrawFrame();
          }
        }, () => client);
        final reached = await until().timeout(const Duration(seconds: 5));
        while (controller.isExporting) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return reached;
      });
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('the bar offers the export, labeled ($label)', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpEditor(tester);

      final phone = await openPhoneExport(tester);
      final button = phone ?? find.byKey(exportButton);
      expect(button, findsOneWidget);
      // On screen and inside the bar, on a phone too.
      final rect = tester.getRect(button);
      expect(rect.right, lessThanOrEqualTo(size.width));
      expect(rect.left, greaterThanOrEqualTo(0));
      // A screen reader names it by its tooltip, as a button.
      if (phone == null) {
        expect(
          tester.getSemantics(button),
          isSemantics(
            tooltip: SlideExportButton.label,
            isButton: true,
            isEnabled: true,
          ),
        );
      } else {
        // A phone's menu row reads its word (#4230).
        expect(find.text('Download'), findsOneWidget);
        expect(tester.widget<MenuItemButton>(button).onPressed, isNotNull);
      }
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('saves the presentation under its own name ($label)', (
      tester,
    ) async {
      await pumpEditor(tester);

      final (name, bytes) = (await runExport(tester, picker.saved))!;

      expect(name, 'Talk.pptx');
      expect(bytes, [1, 2, 3]);
      // A saved presentation is exported as it is, with no save first.
      expect(requests, [
        'GET /api/v0/files/download',
        'GET /api/v0/files/export/pptx',
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('saves unsaved edits before exporting ($label)', (
      tester,
    ) async {
      await pumpEditor(tester);
      await tester.tap(find.byKey(const ValueKey('slide_panel_add')));
      await tester.pumpAndSettle();

      await runExport(tester, picker.saved);

      final upload = requests.indexWhere((r) => r.startsWith('POST'));
      final export = requests.indexOf('GET /api/v0/files/export/pptx');
      expect(upload, isNonNegative, reason: '$requests');
      expect(upload, lessThan(export), reason: '$requests');
      // The save went out ahead of the autosave, which is left with nothing.
      await tester.pump(const Duration(seconds: 3));
      expect(requests.where((r) => r.startsWith('POST')), hasLength(1));
    });

    testWidgets('says so when the export fails ($label)', (tester) async {
      exportResponse = () => http.Response('{"error":"boom"}', 500);
      await pumpEditor(tester);

      await runExport(
        tester,
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );

      expect(
        find.text(
          Errors.message(ApiException(500, ''), 'export the presentation'),
        ),
        findsOneWidget,
      );
      // The dialog was answered before the export failed, so the empty file
      // it left at the chosen path is cleaned up rather than kept.
      expect(saveDir.listSync(), isEmpty);
    });
  }
}
