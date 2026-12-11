import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_date.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/widgets/image_viewer/metadata_content.dart';

import '../../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #4174: the info panel shows the date in use on the photo's own clock,
/// what the camera said when it was corrected, and an edit only to someone
/// who may make one.
void main() {
  PhotoMetadata meta(PhotoTakenDate? date) => PhotoMetadata(
    fileName: 'a.jpg',
    fileSize: 1,
    mtime: DateTime(2022, 9, 22),
    width: 10,
    height: 10,
    date: date,
    albums: const [],
  );

  Future<void> pump(
    WidgetTester tester,
    PhotoMetadata metadata, {
    VoidCallback? onEditDate,
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ListView(
              children: MetadataContent.sections(
                context: context,
                name: 'a.jpg',
                metadata: metadata,
                loading: false,
                onAlbumTap: (_) {},
                onEditDate: onEditDate,
              ),
            ),
          ),
        ),
      ),
    );
  }

  final corrected = PhotoTakenDate(
    current: PhotoDateValue(
      takenAt: DateTime.utc(2024, 5, 14, 12, 2),
      offsetMinutes: 60,
    ),
    edited: true,
    original: PhotoDateValue(
      takenAt: DateTime.utc(2024, 5, 14, 12, 2),
      offsetMinutes: 0,
    ),
  );

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('a corrected date says what the camera said ($size)', (
      tester,
    ) async {
      await pump(tester, meta(corrected), onEditDate: () {}, size: size);

      expect(find.textContaining('UTC+1'), findsOneWidget);
      expect(find.textContaining('Camera said'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('photo_info_edit_date')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the edit reaches its callback', (tester) async {
    var edits = 0;
    await pump(tester, meta(corrected), onEditDate: () => edits++);
    await tester.tap(find.byKey(const ValueKey('photo_info_edit_date')));
    expect(edits, 1);
  });

  testWidgets('a reader sees the date and no edit', (tester) async {
    await pump(
      tester,
      meta(
        PhotoTakenDate(
          current: PhotoDateValue(takenAt: DateTime.utc(2024, 5, 14, 12)),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('photo_info_edit_date')), findsNothing);
    expect(find.textContaining('Camera said'), findsNothing);
    expect(find.text('Estimated from file date'), findsNothing);
  });
}
