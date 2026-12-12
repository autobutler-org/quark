// cspell:ignore gcode toolpath
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/controllers/code_viewer_controller.dart';
import 'package:quark/controllers/gcode_viewer_controller.dart';
import 'package:quark/pages/gcode_viewer_page.dart';
import 'package:quark/router.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// Two square layers, 10 mm across.
final Uint8List twoLayers = Uint8List.fromList(
  utf8.encode('''
G90
M82
G1 Z0.2
G1 X10 Y0 E1
G1 X10 Y10 E2
G1 Z0.4
G1 X0 Y10 E3
G1 X0 Y0 E4
'''),
);

/// The G-code viewer page (#3229): the toolpath at its top layer, the
/// scrubber reaching the controller, and the error with Retry.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  ReadCodeRangeFn serving(Uint8List bytes) =>
      (path, {required start, required length, serial}) async => (
        bytes: Uint8List.sublistView(
          bytes,
          start.clamp(0, bytes.length),
          (start + length).clamp(0, bytes.length),
        ),
        totalSize: bytes.length,
      );

  Future<GcodeViewerController> pumpViewer(
    WidgetTester tester, {
    ReadCodeRangeFn? readRange,
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    const filePath = 'prints/cup.gcode';
    final controller = GcodeViewerController(
      path: filePath,
      readRange: readRange ?? serving(twoLayers),
      yieldToUi: () async {},
    );
    addTearDown(controller.dispose);
    final router = GoRouter(
      initialLocation: AppRoutes.gcodeViewerPath(filePath),
      routes: [
        GoRoute(
          path: '${AppRoutes.files}/:path(.*)',
          builder: (_, state) =>
              Scaffold(body: Text('folder:${state.pathParameters['path']}')),
        ),
        GoRoute(
          path: '${AppRoutes.gcodeViewer}/:path(.*)',
          builder: (_, state) => GcodeViewerPage(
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
    return controller;
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('draws the top layer with the file size at ${size.width}', (
      tester,
    ) async {
      await pumpViewer(tester, size: size);
      expect(tester.takeException(), isNull);
      expect(find.text('cup.gcode'), findsOneWidget);
      expect(find.byType(QuarkGcodeViewer), findsOneWidget);
      expect(find.text('Layer 2 of 2 · Z 0.40 mm'), findsOneWidget);
      expect(find.text('2 layers'), findsOneWidget);
      expect(find.text('G-code · ${twoLayers.length} B'), findsOneWidget);
    });
  }

  testWidgets('the scrubber and travels toggle reach the controller', (
    tester,
  ) async {
    final controller = await pumpViewer(tester);
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_layer_down')));
    await tester.pump();
    expect(controller.layer, 0);
    expect(find.text('Layer 1 of 2 · Z 0.20 mm'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_travels_toggle')));
    await tester.pump();
    expect(controller.showTravels, isTrue);
  });

  testWidgets('a failed read shows the error, and Retry loads', (tester) async {
    var fail = true;
    final serve = serving(twoLayers);
    await pumpViewer(
      tester,
      readRange: (path, {required start, required length, serial}) async {
        if (fail) throw ApiException(500, 'boom');
        return serve(path, start: start, length: length, serial: serial);
      },
    );
    expect(
      find.text(Errors.message(ApiException(500, ''), 'load the toolpath')),
      findsOneWidget,
    );
    fail = false;
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_retry')));
    await tester.pumpAndSettle();
    expect(find.text('2 layers'), findsOneWidget);
  });
}
