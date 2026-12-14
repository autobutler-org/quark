import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/video_chapters_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// #4711: a video's chapters load for the seek bar; a failure leaves none
/// and keeps the error for the chapter list.
void main() {
  test('loads the chapters for the video', () async {
    final chapters = VideoChaptersController(
      relPath: 'Films/Heist.mkv',
      serial: 'USB1',
      load: (relPath, {serial}) async {
        expect((relPath, serial), ('Films/Heist.mkv', 'USB1'));
        return const [ChapterItem(start: Duration.zero, title: 'Opening')];
      },
    );
    expect(chapters.isLoading, isTrue);
    await chapters.load();
    expect(chapters.isLoading, isFalse);
    expect(chapters.error, null);
    expect(chapters.chapters, const [
      ChapterItem(start: Duration.zero, title: 'Opening'),
    ]);
  });

  test('a failed load leaves no chapters and keeps the error', () async {
    final failure = Exception('offline');
    final chapters = VideoChaptersController(
      relPath: 'Films/Heist.mkv',
      load: (_, {serial}) async => throw failure,
    );
    await chapters.load();
    expect(chapters.isLoading, isFalse);
    expect(chapters.chapters, isEmpty);
    expect(chapters.error, same(failure));
  });
}
