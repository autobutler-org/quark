import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The library's scanning and settled-empty states, including the upload and
/// scan actions (#6085).
void main() {
  testBothViewports('shows scanning state without upload or scan actions', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      MusicLibraryEmptyState(isScanning: true, onUpload: () {}, onScan: () {}),
      size: size,
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text('Scanning your music'), findsOneWidget);
    expect(find.text('No music yet'), findsNothing);
    expect(find.byKey(const ValueKey('music_empty_upload')), findsNothing);
    expect(find.byKey(const ValueKey('music_scan')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows upload music for a member without scan', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      MusicLibraryEmptyState(onUpload: () => events.add('upload')),
      size: size,
    );

    expect(find.byType(QuarkLoader), findsNothing);
    expect(find.text('No music yet'), findsOneWidget);
    expect(
      find.text(
        'Upload songs from this device. Music you put in Files shows up here '
        'too.',
      ),
      findsOneWidget,
    );
    final upload = find.byKey(const ValueKey('music_empty_upload'));
    expect(upload, findsOneWidget);
    expect(tester.widget(upload), isA<FilledButton>());
    expect(find.byKey(const ValueKey('music_scan')), findsNothing);

    await tester.tap(upload);
    await tester.pump();
    expect(events, ['upload']);
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  testBothViewports('shows upload and outlined scan for an admin', (
    tester,
    size,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      MusicLibraryEmptyState(
        onUpload: () => events.add('upload'),
        onScan: () => events.add('scan'),
      ),
      size: size,
    );

    final upload = find.byKey(const ValueKey('music_empty_upload'));
    final scan = find.byKey(const ValueKey('music_scan'));
    expect(upload, findsOneWidget);
    expect(scan, findsOneWidget);
    expect(tester.widget(upload), isA<FilledButton>());
    expect(tester.widget(scan), isA<OutlinedButton>());
    // Both buttons fit within the viewport width (including 360px phones).
    expect(tester.getRect(upload).right, lessThanOrEqualTo(size.width));
    expect(tester.getRect(scan).right, lessThanOrEqualTo(size.width));

    await tester.tap(upload);
    await tester.tap(scan);
    await tester.pump();

    expect(events, ['upload', 'scan']);
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  testTextScales('admin empty state holds together at large text', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      MusicLibraryEmptyState(onUpload: () {}, onScan: () {}),
      size: size,
    );
    await expectHoldsTogether(tester, size);
  });

  testWidgets('omits both buttons when callbacks are absent', (tester) async {
    await pumpAt(tester, const MusicLibraryEmptyState());

    expect(find.text('No music yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('music_empty_upload')), findsNothing);
    expect(find.byKey(const ValueKey('music_scan')), findsNothing);
  });

  testWidgets('shows only outlined scan when only onScan is provided', (
    tester,
  ) async {
    final events = <String>[];
    await pumpAt(
      tester,
      MusicLibraryEmptyState(onScan: () => events.add('scan')),
    );

    expect(find.byKey(const ValueKey('music_empty_upload')), findsNothing);
    final scan = find.byKey(const ValueKey('music_scan'));
    expect(scan, findsOneWidget);
    expect(tester.widget(scan), isA<OutlinedButton>());
    await tester.tap(scan);
    await tester.pump();
    expect(events, ['scan']);
  });
}
