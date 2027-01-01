import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/slide_editor_controller.dart';
import 'package:quark/pages/slide_editor_page.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/copy_download.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_file_picker_platform.dart';
import '../support/geist.dart';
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

  setUpAll(() async {
    mockSecureStorage();
    // Menu rows as wide as on a device: the test font draws a full em a glyph.
    await loadGeist();
  });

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

  late SlideEditorController controller;

  Future<void> pumpEditor(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
  }) async {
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
  Future<Finder?> openPhoneExport(WidgetTester tester, Size size) async {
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
    // The bar's button opens a menu naming the format (#6095).
    await tester.tap(find.byKey(exportButton));
    await tester.pumpAndSettle();
    final result = await tester.runAsync(() async {
      // The save before an export uploads through a client of its own.
      await http.runWithClient(() async {
        await tester.tap(
          find.byKey(const ValueKey('slide_editor_export_default')),
        );
        // A menu entry acts after the next frame.
        await tester.pump();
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

  for (final (label, size) in const [
    ('narrow', Size(360, 640)),
    ('wide', Size(1280, 800)),
  ]) {
    testWidgets('the bar offers the export, labeled ($label)', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpEditor(tester, size: size);

      final phone = await openPhoneExport(tester, size);
      final button = phone ?? find.byKey(exportButton);
      expect(button, findsOneWidget);
      // On screen and inside the bar, on a phone too.
      final rect = tester.getRect(button);
      expect(rect.right, lessThanOrEqualTo(size.width));
      expect(rect.left, greaterThanOrEqualTo(0));
      // A screen reader names it by its tooltip, as a button.
      if (phone == null) {
        expect(
          tester.getSemantics(find.byTooltip('Download as PowerPoint')),
          isSemantics(
            tooltip: 'Download as PowerPoint',
            isButton: true,
            isEnabled: true,
          ),
        );
      } else {
        // A phone's menu row reads its word (#4230).
        expect(find.text('Download as PowerPoint'), findsOneWidget);
        expect(find.text('Other formats…'), findsOneWidget);
        expect(tester.widget<MenuItemButton>(button).onPressed, isNotNull);
      }
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }

  testWidgets('saves the presentation under its own name', (tester) async {
    await pumpEditor(tester);

    final (name, bytes) = (await runExport(tester, picker.saved))!;

    expect(name, 'Talk.pptx');
    expect(bytes, [1, 2, 3]);
    // A saved presentation is exported as it is, with no save first.
    expect(requests, [
      'GET $apiBasePath/files/download',
      'GET $apiBasePath/files/export/pptx',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('saves unsaved edits before exporting', (tester) async {
    await pumpEditor(tester);
    await tester.tap(find.byKey(const ValueKey('slide_panel_add')));
    await tester.pumpAndSettle();

    await runExport(tester, picker.saved);

    final upload = requests.indexWhere((r) => r.startsWith('POST'));
    final export = requests.indexOf('GET $apiBasePath/files/export/pptx');
    expect(upload, isNonNegative, reason: '$requests');
    expect(upload, lessThan(export), reason: '$requests');
    // The save went out ahead of the autosave, which is left with nothing.
    await tester.pump(const Duration(seconds: 3));
    expect(requests.where((r) => r.startsWith('POST')), hasLength(1));
  });

  testWidgets('says so when the export fails', (tester) async {
    exportResponse = () => http.Response('{"error":"boom"}', 500);
    await pumpEditor(tester);

    await runExport(
      tester,
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );

    expect(
      find.text(Errors.message(ApiException(500, ''), 'download the file')),
      findsOneWidget,
    );
    // The dialog was answered before the export failed, so the empty file
    // it left at the chosen path is cleaned up rather than kept.
    expect(saveDir.listSync(), isEmpty);
  });

  for (final (label, size) in const [
    ('narrow', Size(360, 640)),
    ('wide', Size(1280, 800)),
  ]) {
    testWidgets('Other formats saves in the one picked and the label follows '
        '(#6095, $label)', (tester) async {
      final saves = <String>[];
      saveDownloadedCopy =
          (
            path, {
            serial,
            required fileName,
            CopyFormat? format,
            document,
            tab,
            onPdfChecked,
          }) async {
            saves.add('$fileName (${format?.name})');
            return (savedAt: '/me', locationKept: false);
          };
      addTearDown(() => saveDownloadedCopy = FilesService.saveCopy);
      await pumpEditor(tester, size: size);

      Future<void> openDownloads() async {
        if (await openPhoneExport(tester, size) == null) {
          await tester.tap(find.byKey(exportButton));
          await tester.pumpAndSettle();
        }
      }

      await openDownloads();
      await tester.tap(
        find.byKey(
          ValueKey(
            size.width < QuarkAppBar.compactBreakpoint
                ? 'slide_more_export_formats'
                : 'slide_editor_export_formats',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('copy_format_powerPoint')),
            )
            .selected,
        isTrue,
      );
      await tester.tap(find.byKey(const ValueKey('copy_format_quark')));
      await tester.pumpAndSettle();

      expect(saves, ['Talk.qslide (quark)']);
      expect(find.text('Saved as a Quark file'), findsOneWidget);
      expect(
        AppSettings.instance.downloadFormatFor('Talk.qslide'),
        CopyFormat.quark,
      );
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      await openDownloads();
      expect(find.text('Download as Quark file'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }
}
