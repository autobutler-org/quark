import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/book_collections_controller.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookCollectionItem;

Book _book(String path, {String serial = ''}) =>
    Book(path: path, fileName: path.split('/').last, deviceSerial: serial);

/// A Quark's collections in memory, as the collection routes answer: each
/// one's books by [Book.key], names unique without case.
class _FakeQuark {
  final names = <int, String>{};
  final books = <int, List<Book>>{};
  final calls = <String>[];
  var _next = 1;

  BookCollection _answer(int id) => BookCollection(
    id: id,
    name: names[id]!,
    bookCount: books[id]!.length,
    coverPath: books[id]!.firstOrNull?.path ?? '',
  );

  int add(String name, [List<Book> inside = const []]) {
    final id = _next++;
    names[id] = name;
    books[id] = [...inside];
    return id;
  }

  BookCollectionsController controller() => BookCollectionsController(
    listCollections: () async => [for (final id in names.keys) _answer(id)],
    createCollection: (name) async {
      calls.add('create $name');
      if (names.values.any((n) => n.toLowerCase() == name.toLowerCase())) {
        throw MessageException('a collection with that name already exists');
      }
      return _answer(add(name));
    },
    renameCollection: (id, name) async {
      calls.add('rename $id $name');
      names[id] = name;
      return _answer(id);
    },
    deleteCollection: (id) async {
      calls.add('delete $id');
      names.remove(id);
      books.remove(id);
    },
    listCollectionBooks: (id) async {
      calls.add('books $id');
      return books[id] ?? (throw ApiException(404, 'list'));
    },
    addToCollection: (id, added) async {
      calls.add('add $id ${added.map((b) => b.key).join(',')}');
      final inside = books[id]!;
      for (final b in added) {
        if (!inside.any((i) => i.key == b.key)) inside.add(b);
      }
      return _answer(id);
    },
    removeFromCollection: (id, removed) async {
      calls.add('remove $id ${removed.map((b) => b.key).join(',')}');
      final keys = {for (final b in removed) b.key};
      books[id]!.removeWhere((b) => keys.contains(b.key));
      return _answer(id);
    },
  );
}

BookCollectionItem _item(BookCollectionsController c, String name) =>
    c.items.firstWhere((i) => i.name == name);

/// The Collections tab's state and its Add to collection sheet (#4895):
/// making, renaming and deleting collections, putting books in and taking
/// them out, and which collections the sheet checks.
void main() {
  late _FakeQuark quark;
  late BookCollectionsController c;

  setUp(() {
    quark = _FakeQuark();
    c = quark.controller();
    addTearDown(c.dispose);
  });

  test('lists the collections by name, without case', () async {
    quark
      ..add('to read', [_book('a.epub')])
      ..add('Book club');

    await c.refresh();

    expect(c.loaded, isTrue);
    expect(c.items.map((i) => i.name), ['Book club', 'to read']);
    expect(c.items.last.bookCount, 1);
    expect(c.items.last.hasCover, isTrue);
    expect(c.collectionFor(c.items.first)!.name, 'Book club');
  });

  test('a failed listing keeps the last one and sets the error', () async {
    quark.add('Book club');
    await c.refresh();
    final broken = BookCollectionsController(
      listCollections: () async => throw ApiException(500, 'list'),
    );
    addTearDown(broken.dispose);

    await broken.refresh();

    expect(broken.loaded, isTrue);
    expect(broken.error, isA<ApiException>());
    expect(c.error, isNull);
  });

  test('create lists the new collection in its place', () async {
    quark.add('Zebras');
    await c.refresh();

    final made = await c.create('Book club');

    expect(made.name, 'Book club');
    expect(c.items.map((i) => i.name), ['Book club', 'Zebras']);
    // A name already taken is the Quark's to refuse.
    await expectLater(c.create('book CLUB'), throwsA(isA<MessageException>()));
    expect(c.items, hasLength(2));
  });

  test('rename and delete change the list', () async {
    final id = quark.add('Holiday');
    quark.add('Book club');
    await c.refresh();

    await c.rename(id, 'Summer holiday');
    expect(c.items.map((i) => i.name), ['Book club', 'Summer holiday']);

    await c.delete(id);
    expect(c.items.map((i) => i.name), ['Book club']);
    expect(quark.calls, ['rename $id Summer holiday', 'delete $id']);
  });

  group('the add sheet', () {
    final dune = _book('Dune.epub');
    final emma = _book('Emma.epub', serial: 'STICK');

    test('checks the collections already holding the book', () async {
      final club = quark.add('Book club', [dune]);
      quark
        ..add('Holiday', [emma])
        ..add('Empty');

      final loading = c.startAdding([dune]);
      expect(c.sheetLoading, isTrue);
      await loading;

      expect(c.sheetLoading, isFalse);
      expect(c.sheetError, isNull);
      expect(c.checkedIds, {'$club'});
      // An empty collection holds nothing, so it is never asked.
      expect(
        quark.calls.where((call) => call.startsWith('books')),
        hasLength(2),
      );
    });

    test('several books check only collections holding every one', () async {
      final both = quark.add('Both', [dune, emma]);
      quark.add('Only Dune', [dune]);

      await c.startAdding([dune, emma]);

      expect(c.checkedIds, {'$both'});
    });

    test('a tap adds the books, and another takes them out', () async {
      final club = quark.add('Book club');
      await c.startAdding([dune, emma]);

      final pending = c.setIn(_item(c, 'Book club'), true);
      expect(c.busyIds, {'$club'});
      await pending;

      expect(c.busyIds, isEmpty);
      expect(c.checkedIds, {'$club'});
      expect(_item(c, 'Book club').bookCount, 2);

      await c.setIn(_item(c, 'Book club'), false);
      expect(c.checkedIds, isEmpty);
      expect(_item(c, 'Book club').bookCount, 0);
      expect(quark.calls.where((call) => !call.startsWith('books')), [
        'add $club Dune.epub,STICK_Emma.epub',
        'remove $club Dune.epub,STICK_Emma.epub',
      ]);
    });

    test('a refused add leaves the check as it was', () async {
      quark.add('Book club');
      final refusing = BookCollectionsController(
        listCollections: () async => [
          const BookCollection(id: 1, name: 'Book club'),
        ],
        addToCollection: (_, _) async => throw ApiException(409, 'add'),
      );
      addTearDown(refusing.dispose);
      await refusing.startAdding([dune]);

      await expectLater(
        refusing.setIn(_item(refusing, 'Book club'), true),
        throwsA(isA<ApiException>()),
      );
      expect(refusing.checkedIds, isEmpty);
      expect(refusing.busyIds, isEmpty);
    });

    test('New collection makes one holding the books, checked', () async {
      await c.startAdding([dune]);

      final made = await c.createWithBooks('Book club');

      expect(made.bookCount, 1);
      expect(c.checkedIds, {'${made.id}'});
      expect(_item(c, 'Book club').bookCount, 1);
    });

    test('a failed load says so, and stopping forgets the books', () async {
      final broken = BookCollectionsController(
        listCollections: () async => throw ApiException(500, 'list'),
      );
      addTearDown(broken.dispose);

      await broken.startAdding([dune]);
      expect(broken.sheetError, isA<ApiException>());
      expect(broken.sheetLoading, isFalse);

      broken.stopAdding();
      expect(broken.adding, isEmpty);
      expect(broken.sheetError, isNull);
    });
  });
}
