import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  const unavailable = {
    PhotoExportFormat.webp: "The Quark can't save this format yet.",
    PhotoExportFormat.avif: "The Quark can't save this format yet.",
    PhotoExportFormat.heic: "The Quark can't save this format yet.",
  };

  /// Pumps the form over [settings], scrolling, as a sheet does, and records
  /// every change.
  Future<List<PhotoExportSettings>> pumpForm(
    WidgetTester tester, {
    PhotoExportSettings settings = const PhotoExportSettings(),
    Size size = wideViewport,
    int photoCount = 1,
    String? folderName,
    bool allowDownload = true,
    bool isExporting = false,
    String? error,
    VoidCallback? onChooseFolder,
    VoidCallback? onExport,
  }) async {
    final changes = <PhotoExportSettings>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhotoExportForm(
          settings: settings,
          photoCount: photoCount,
          unavailableFormats: unavailable,
          folderName: folderName,
          allowDownload: allowDownload,
          isExporting: isExporting,
          error: error,
          onChanged: changes.add,
          onChooseFolder: onChooseFolder ?? () {},
          onExport: onExport ?? () {},
          onCancel: () {},
        ),
      ),
      size: size,
    );
    return changes;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.tap(find.byKey(ValueKey(key)));
    await tester.pump();
  }

  testBothViewports('lays out every section without overflowing', (
    tester,
    size,
  ) async {
    await pumpForm(
      tester,
      size: size,
      photoCount: 12,
      error: "Couldn't export the photos.",
    );

    for (final title in ['Size', 'Format', 'Quality: 90', 'Metadata']) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('Export 12 photos'), findsOneWidget);
    expect(find.text('Beside the originals'), findsOneWidget);
    expect(find.text("Couldn't export the photos."), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('picks a preset size, a format, a metadata policy', (
    tester,
  ) async {
    final changes = await pumpForm(tester);

    await tapKey(tester, 'photo_export_size_2048');
    await tapKey(tester, 'photo_export_format_png');
    await tapKey(tester, 'photo_export_metadata_remove-location-camera');
    await tapKey(tester, 'photo_export_where_download');

    expect(changes.map((s) => s.longEdge), contains(2048));
    expect(changes.map((s) => s.format), contains(PhotoExportFormat.png));
    expect(
      changes.map((s) => s.metadata),
      contains(PhotoExportMetadata.removeLocationAndCamera),
    );
    expect(changes.last.destination, PhotoExportDestination.download);
  });

  testWidgets('a format the Quark cannot save is shown but not picked', (
    tester,
  ) async {
    final changes = await pumpForm(tester);

    await tapKey(tester, 'photo_export_format_heic');

    expect(changes, isEmpty);
    expect(
      find.text("WebP, AVIF and HEIC: The Quark can't save this format yet."),
      findsOneWidget,
    );
  });

  testWidgets('a custom size is typed in and checked', (tester) async {
    final changes = await pumpForm(
      tester,
      settings: const PhotoExportSettings(customSize: true, longEdge: 20000),
    );

    expect(find.text('At most 16384 px'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('photo_export_submit')),
          )
          .enabled,
      isFalse,
    );

    await tester.enterText(
      find.byKey(const ValueKey('photo_export_custom_size')),
      '3000',
    );
    expect(changes.last.longEdge, 3000);
  });

  testWidgets('quality shows only for a lossy format', (tester) async {
    await pumpForm(
      tester,
      settings: const PhotoExportSettings(format: PhotoExportFormat.png),
    );
    expect(find.byKey(const ValueKey('photo_export_quality')), findsNothing);
  });

  testWidgets('choosing a folder asks the caller, then names it', (
    tester,
  ) async {
    var asked = 0;
    final changes = await pumpForm(tester, onChooseFolder: () => asked++);
    await tapKey(tester, 'photo_export_where_folder');
    expect(asked, 1);
    expect(changes, isEmpty);

    await pumpForm(
      tester,
      settings: const PhotoExportSettings(
        destination: PhotoExportDestination.folder,
      ),
      folderName: 'For Mom',
      allowDownload: false,
    );
    expect(find.text('For Mom'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('photo_export_where_download')),
      findsNothing,
    );
  });

  testWidgets('Export runs once, and not while exporting', (tester) async {
    var exports = 0;
    await pumpForm(tester, onExport: () => exports++);
    await tapKey(tester, 'photo_export_submit');
    expect(exports, 1);

    await pumpForm(tester, isExporting: true, onExport: () => exports++);
    await tester.ensureVisible(
      find.byKey(const ValueKey('photo_export_submit')),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_export_submit')));
    expect(exports, 1);
  });

  testWidgets('a screen reader hears what the slider sets', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpForm(tester, settings: const PhotoExportSettings(quality: 80));

    expect(find.semantics.byValue('Quality 80'), findsOne);
    semantics.dispose();
  });
}
