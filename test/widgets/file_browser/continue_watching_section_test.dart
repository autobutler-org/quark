import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/in_progress_video.dart';
import 'package:quark/models/playback_position.dart';
import 'package:quark/widgets/file_browser/continue_listening_section.dart';
import 'package:quark/widgets/file_browser/continue_watching_section.dart';

const _onDrive = InProgressVideo(
  relPath: 'Movies/Heist.mp4',
  name: 'Heist.mp4',
  state: PlaybackPosition(
    position: Duration(minutes: 41),
    duration: Duration(minutes: 118),
  ),
);

const _onUsb = InProgressVideo(
  relPath: 'clip.mp4',
  name: 'clip.mp4',
  deviceSerial: 'USB1',
  state: PlaybackPosition(position: Duration(seconds: 30)),
);

/// The Continue watching row on Files (#2985): it fetches, maps each video to
/// a card, opens the one tapped, and hides itself when there is nothing to
/// resume.
void main() {
  late List<Completer<List<InProgressVideo>>> fetches;
  late List<InProgressVideo> opened;

  Future<List<InProgressVideo>> fakeList({int limit = 20}) {
    final completer = Completer<List<InProgressVideo>>();
    fetches.add(completer);
    return completer.future;
  }

  Future<void> pumpSection(WidgetTester tester, {int refreshToken = 0}) =>
      tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ContinueWatchingSection(
              refreshToken: refreshToken,
              listInProgress: fakeList,
              onOpen: opened.add,
            ),
          ),
        ),
      );

  setUp(() {
    fetches = [];
    opened = [];
  });

  testWidgets('shows each video and opens the one tapped', (tester) async {
    await pumpSection(tester);
    expect(find.text('Continue watching'), findsNothing);

    fetches.single.complete([_onDrive, _onUsb]);
    await tester.pump();
    expect(find.text('Continue watching'), findsOneWidget);
    expect(find.text('Heist.mp4'), findsOneWidget);
    expect(find.text('Movies'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('continue_watching_USB1:clip.mp4')),
    );
    await tester.tap(
      find.byKey(const ValueKey('continue_watching_Movies/Heist.mp4')),
    );
    expect(opened, [_onUsb, _onDrive]);
  });

  testWidgets('shows nothing when nothing is in progress or the fetch fails', (
    tester,
  ) async {
    await pumpSection(tester);
    fetches.single.complete([]);
    await tester.pump();
    expect(find.text('Continue watching'), findsNothing);

    await pumpSection(tester, refreshToken: 1);
    fetches.last.completeError(Exception('offline'));
    await tester.pump();
    expect(find.text('Continue watching'), findsNothing);
  });

  testWidgets('a refresh keeps the row up until the new list lands', (
    tester,
  ) async {
    await pumpSection(tester);
    fetches.single.complete([_onDrive]);
    await tester.pump();

    await pumpSection(tester, refreshToken: 1);
    expect(fetches, hasLength(2));
    expect(find.text('Heist.mp4'), findsOneWidget);

    fetches.last.complete([_onUsb]);
    await tester.pumpAndSettle();
    expect(find.text('Heist.mp4'), findsNothing);
    expect(find.text('clip.mp4'), findsOneWidget);
  });

  testWidgets(
    'ContinueListeningSection renders audiobooks separately (#4932)',
    (tester) async {
      const audiobook = InProgressVideo(
        relPath: 'Audiobooks/Dune',
        name: 'Dune',
        isFolder: true,
        state: PlaybackPosition(
          position: Duration(minutes: 20),
          duration: Duration(minutes: 60),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ContinueListeningSection(
              listInProgress: fakeList,
              onOpen: opened.add,
            ),
          ),
        ),
      );

      fetches.single.complete([audiobook]);
      await tester.pump();

      expect(find.text('Continue listening'), findsOneWidget);
      expect(find.text('Continue watching'), findsNothing);
      expect(
        find.byKey(const ValueKey('continue_listening_row')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('continue_listening_Audiobooks/Dune')),
      );
      expect(opened, [audiobook]);
    },
  );
}
