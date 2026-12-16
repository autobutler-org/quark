import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/audio_bookmarks_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show MusicBookmarkItem;

/// #4931: a long file's bookmarks, read, added in place and deleted.
void main() {
  const early = MusicBookmarkItem(id: 1, position: Duration(minutes: 1));
  const late_ = MusicBookmarkItem(
    id: 2,
    position: Duration(minutes: 30),
    note: 'Late',
  );

  AudioBookmarksController controller({
    List<MusicBookmarkItem> stored = const [early, late_],
    Object? loadError,
    Object? deleteError,
    List<int>? deleted,
  }) => AudioBookmarksController(
    relPath: 'Books/book.m4b',
    serial: 'USB1',
    load: (relPath, {serial}) async {
      if (loadError != null) throw loadError;
      return stored;
    },
    add: (relPath, {serial, required position, note = ''}) async =>
        MusicBookmarkItem(id: 3, position: position, note: note),
    delete: (id) async {
      if (deleteError != null) throw deleteError;
      deleted?.add(id);
    },
  );

  test('loads the bookmarks', () async {
    final bookmarks = controller();
    expect(bookmarks.isLoading, isTrue);

    await bookmarks.load();

    expect(bookmarks.isLoading, isFalse);
    expect(bookmarks.bookmarks, [early, late_]);
    expect(bookmarks.error, isNull);
  });

  test('a failed load keeps the error', () async {
    final bookmarks = controller(loadError: const ApiException(500));

    await bookmarks.load();

    expect(bookmarks.bookmarks, isEmpty);
    expect(bookmarks.error, isA<ApiException>());
    expect(bookmarks.deleteFailed, isFalse);
  });

  test('a new bookmark lands in position order', () async {
    final bookmarks = controller();
    await bookmarks.load();

    await bookmarks.add(const Duration(minutes: 10), 'Middle');

    expect(bookmarks.bookmarks.map((b) => b.id), [1, 3, 2]);
    expect(bookmarks.bookmarks[1].note, 'Middle');
  });

  test('delete removes it, and one already gone too', () async {
    final deleted = <int>[];
    final bookmarks = controller(deleted: deleted);
    await bookmarks.load();

    await bookmarks.delete(early);
    expect(deleted, [1]);
    expect(bookmarks.bookmarks, [late_]);

    final gone = controller(deleteError: const ApiException(404));
    await gone.load();
    await gone.delete(late_);
    expect(gone.bookmarks, [early]);
    expect(gone.error, isNull);
  });

  test('a failed delete keeps the bookmark and says so', () async {
    final bookmarks = controller(deleteError: const ApiException(500));
    await bookmarks.load();

    await bookmarks.delete(early);

    expect(bookmarks.bookmarks, [early, late_]);
    expect(bookmarks.error, isA<ApiException>());
    expect(bookmarks.deleteFailed, isTrue);
    expect(bookmarks.isDeleting, isFalse);
  });
}
