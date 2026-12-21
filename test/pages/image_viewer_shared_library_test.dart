import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/shared_library.dart';
import 'package:quark/pages/image_viewer_page.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/tap_target_guidelines.dart' show setViewport;

/// #4181: the viewer moves its photo into the shared library or back out,
/// and closes on the list it came from.
void main() {
  // 64x64 solid PNG: the viewer needs real bytes to decode.
  final bytes = Uint8List.fromList(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
      'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
      'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
      'gg==',
    ),
  );
  const on = SharedLibrary(path: 'groups/everyone/Shared library');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    resetSharedHttpClient();
    sharedHttpClientFactory = () =>
        MockClient((_) async => http.Response('{}', 200));
  });

  tearDown(() {
    resetSharedHttpClient();
    sharedHttpClientFactory = buildLocalTrustHttpClient;
  });

  /// Opens the viewer's More menu on [relPath]. The list gets what each
  /// closed viewer answered: whether the list behind it changed.
  Future<List<bool?>> openMenu(
    WidgetTester tester, {
    String relPath = 'Trip/beach.jpg',
    SharedLibrary library = on,
    required Future<void> Function(
      ({String serial, String relPath}) photo, {
      required bool add,
    })
    move,
  }) async {
    setViewport(tester, const Size(390, 844));
    final closed = <bool?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => closed.add(
                await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => ImageViewerPage(
                      bytes: bytes,
                      name: relPath.split('/').last,
                      relPath: relPath,
                      serial: '',
                      sharedLibrary: library,
                      moveToShared: move,
                    ),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(QuarkIcons.more_vert));
    await tester.pumpAndSettle();
    return closed;
  }

  final entry = find.byKey(const ValueKey('image_viewer_more_shared_library'));

  for (final (relPath, add, label) in [
    ('Trip/beach.jpg', true, 'Add to shared library'),
    (
      'groups/everyone/Shared library/2026/08/beach.jpg',
      false,
      'Remove from shared library',
    ),
  ]) {
    testWidgets('"$label" moves the photo and closes', (tester) async {
      final moves = <(String, bool)>[];
      final closed = await openMenu(
        tester,
        relPath: relPath,
        move: (photo, {required add}) async => moves.add((photo.relPath, add)),
      );
      expect(find.text(label), findsOneWidget);

      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();

      expect(moves, [(relPath, add)]);
      expect(closed, [true]);
    });
  }

  testWidgets('a photo that stayed keeps the viewer open and says why', (
    tester,
  ) async {
    final closed = await openMenu(
      tester,
      move: (photo, {required add}) async =>
          throw Errors.sharedLibrarySkip('read_only'),
    );

    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(closed, isEmpty);
    expect(
      find.text('You can only move photos you have permission to change.'),
      findsOneWidget,
    );
  });

  testWidgets('offers nothing while the library is off', (tester) async {
    await openMenu(
      tester,
      library: const SharedLibrary.off(),
      move: (photo, {required add}) async {},
    );

    expect(entry, findsNothing);
  });
}
