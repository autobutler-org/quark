import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:quark/models/author_rename.dart';
import 'package:quark/models/book.dart';
import 'package:quark/models/book_collection.dart';
import 'package:quark/models/book_details.dart';
import 'package:quark/models/book_edit.dart';
import 'package:quark/models/book_filters.dart';
import 'package:quark/models/book_group.dart';
import 'package:quark/models/book_sort.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show BookEditValue, BookKindFilter, BookStatusFilter;

/// The books API: `GET /api/v1/books`, every PDF and EPUB on every managed
/// drive that the signed-in user can read, with its title, authors and the
/// user's reading progress (#1678, #3712, #4886).
///
/// [Book.deviceSerial] is empty for a book on the internal drive.
///
/// It also answers one book's details for About this book (#4896), marks
/// a book finished or unread for the signed-in reader, through the reading
/// API (#4847, #4891), lists the library's authors and series (#4893), and
/// keeps the reader's own collections and the books in them (#4885, #4895).
class BooksService with AuthenticatedService {
  BooksService._();
  static final BooksService instance = BooksService._();

  /// Lists every book in the order [sort], sorted by the Quark, narrowed by
  /// [filters]' search, reading state and kind (#4892). [BookFilters.drive]
  /// is the caller's to apply; the API has no drive filter.
  ///
  /// api: GET /api/v1/books
  static Future<List<Book>> list(
    BookSort sort, [
    BookFilters filters = const BookFilters(),
  ]) async {
    final status = switch (filters.status) {
      BookStatusFilter.all => null,
      BookStatusFilter.unread => 'unread',
      BookStatusFilter.reading => 'reading',
      BookStatusFilter.finished => 'finished',
    };
    final format = switch (filters.kind) {
      BookKindFilter.all => null,
      BookKindFilter.epub => 'epub',
      BookKindFilter.pdf => 'pdf',
      BookKindFilter.cbz => 'comic',
      BookKindFilter.audiobook => 'audiobook',
    };
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$apiBasePath/books',
        queryParameters: {
          'sort': sort.id,
          if (filters.query.isNotEmpty) 'q': filters.query,
          'status': ?status,
          'format': ?format,
        },
      ),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'list books');
    }
    final decoded = jsonDecode(response.body);
    return [
      for (final json
          in (decoded is List ? decoded : const <Object?>[])
              .whereType<Map<String, dynamic>>())
        Book.fromJson(json),
    ];
  }

  /// What the Quark knows about [book] past the listing, for About this
  /// book (#4896): its publication, description, and when the signed-in
  /// reader started and finished it. Null when the Quark has not read the
  /// book yet, as while a drive's first scan runs.
  ///
  /// api: GET /api/v1/books/details
  static Future<BookDetails?> details(Book book) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(
        path: '$apiBasePath/books/details',
        queryParameters: {
          'path': book.path,
          if (book.deviceSerial.isNotEmpty) 'serial': book.deviceSerial,
        },
      ),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'get a book\'s details');
    }
    final decoded = jsonDecode(response.body);
    return BookDetails.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// [book]'s title, authors and series as they read now, beside what the
  /// book itself says (#5228). For someone who can change the book.
  ///
  /// api: GET /api/v1/books/edits
  static Future<BookEdit> getEdit(Book book) async => _edit(
    await instance.authenticatedGet(_editUri(book)),
    'get a book\'s own details',
  );

  /// Corrects how [book]'s details read, for everyone who can see it. A
  /// field that matches what the book says is not a correction.
  ///
  /// api: PUT /api/v1/books/edits
  static Future<BookEdit> saveEdit(Book book, BookEditValue value) async =>
      _edit(
        await instance.authenticatedPut(
          apiBaseUri.replace(path: '$apiBasePath/books/edits'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'relPath': book.path,
            'deviceSerial': book.deviceSerial,
            'title': value.title,
            'authors': value.authors,
            'series': value.series,
            'seriesIndex': value.seriesNumber,
          }),
        ),
        'correct a book\'s details',
      );

  /// Makes [picture] the cover of [book] for everyone who can see it
  /// (#5229). The Quark keeps its own copy, scaled down.
  ///
  /// api: PUT /api/v1/books/cover
  static Future<BookEdit> saveCover(Book book, Uint8List picture) async {
    final request = http.MultipartRequest('PUT', _editUri(book, 'cover'))
      ..files.add(
        http.MultipartFile.fromBytes('cover', picture, filename: 'cover'),
      );
    return _edit(
      await http.Response.fromStream(await instance.authenticatedSend(request)),
      'change a book\'s cover',
    );
  }

  /// Drops the cover someone chose for [book], so it shows its own.
  ///
  /// api: DELETE /api/v1/books/cover
  static Future<BookEdit> dropCover(Book book) async => _edit(
    await instance.authenticatedDelete(_editUri(book, 'cover')),
    'use a book\'s own cover',
  );

  /// Drops every correction to [book], its cover included, so it shows its own details.
  ///
  /// api: DELETE /api/v1/books/edits
  static Future<BookEdit> dropEdit(Book book) async => _edit(
    await instance.authenticatedDelete(_editUri(book)),
    'use a book\'s own details',
  );

  /// Where [book]'s corrections are, or with [what] its `cover`, for the
  /// callers that name it in the address.
  ///
  /// api: none
  static Uri _editUri(Book book, [String what = 'edits']) => apiBaseUri.replace(
    path: '$apiBasePath/books/$what',
    queryParameters: {
      'path': book.path,
      if (book.deviceSerial.isNotEmpty) 'serial': book.deviceSerial,
    },
  );

  static BookEdit _edit(http.Response response, String context) {
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, context);
    }
    final decoded = jsonDecode(response.body);
    return BookEdit.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// Marks [book] finished, or unread, for the signed-in reader. Unread
  /// forgets the reader's place in it too. Audiobooks store their progress in
  /// playback state, so they go through [PlaybackPositionService.setWatched].
  ///
  /// api: PUT /api/v1/reading/finished
  static Future<void> setFinished(Book book, {required bool finished}) async {
    if (book.isAudiobook) {
      await PlaybackPositionService.setWatched(
        book.path,
        serial: book.deviceSerial.isEmpty ? null : book.deviceSerial,
        watched: finished,
      );
      return;
    }
    final response = await instance.authenticatedPut(
      apiBaseUri.replace(path: '$apiBasePath/reading/finished'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({
        'relPath': book.path,
        'deviceSerial': book.deviceSerial,
        'finished': finished,
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'set a book finished');
    }
  }

  /// Lists every author with a book the signed-in reader can read, by name
  /// without case (#4886). Books that name no author are not in it.
  ///
  /// api: GET /api/v1/books/authors
  static Future<List<BookGroup>> listAuthors() => _listGroups('authors');

  /// Corrects every book by [from] that the reader can change so it is by [to]
  /// (#5230), joining the two when [to] is already an author. All of them
  /// change or none does.
  ///
  /// api: POST /api/v1/books/authors/rename
  static Future<AuthorRename> renameAuthor(String from, String to) async =>
      _renamed(
        await instance.authenticatedPost(
          apiBaseUri.replace(path: '$apiBasePath/books/authors/rename'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'from': from, 'to': to}),
        ),
        'rename an author',
      );

  /// Puts back what [rename] changed.
  ///
  /// api: POST /api/v1/books/authors/rename/undo
  static Future<AuthorRename> undoRenameAuthor(AuthorRename rename) async =>
      _renamed(
        await instance.authenticatedPost(
          apiBaseUri.replace(path: '$apiBasePath/books/authors/rename/undo'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'before': rename.before}),
        ),
        'undo renaming an author',
      );

  static AuthorRename _renamed(http.Response response, String context) {
    if (response.statusCode != 200) {
      throwApiError(
        response.statusCode,
        serverErrorText(response.body),
        context,
      );
    }
    final decoded = jsonDecode(response.body);
    return AuthorRename.fromJson(
      decoded is Map<String, dynamic> ? decoded : const {},
    );
  }

  /// Lists every series with a book the signed-in reader can read, by name
  /// without case (#4886).
  ///
  /// api: GET /api/v1/books/series
  static Future<List<BookGroup>> listSeries() => _listGroups('series');

  /// Lists `/books/<kind>`, the authors or the series.
  ///
  /// api: none
  static Future<List<BookGroup>> _listGroups(String kind) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(path: '$apiBasePath/books/$kind'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'list book $kind');
    }
    final decoded = jsonDecode(response.body);
    return [
      for (final json
          in (decoded is List ? decoded : const <Object?>[])
              .whereType<Map<String, dynamic>>())
        BookGroup.fromJson(json),
    ];
  }

  /// Lists the signed-in reader's collections, by name.
  ///
  /// api: GET /api/v1/books/collections
  static Future<List<BookCollection>> listCollections() async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(path: '$apiBasePath/books/collections'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'list book collections');
    }
    final decoded = jsonDecode(response.body);
    return [
      for (final json
          in (decoded is List ? decoded : const <Object?>[])
              .whereType<Map<String, dynamic>>())
        BookCollection.fromJson(json),
    ];
  }

  /// Makes an empty collection called [name].
  ///
  /// api: POST /api/v1/books/collections
  static Future<BookCollection> createCollection(String name) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$apiBasePath/books/collections'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    return _collection(response, 201, 'create a book collection');
  }

  /// Renames the collection [id] to [name].
  ///
  /// api: PATCH /api/v1/books/collections/{id}
  static Future<BookCollection> renameCollection(int id, String name) async {
    final response = await instance.authenticatedPatch(
      apiBaseUri.replace(path: '$apiBasePath/books/collections/$id'),
      headers: const {'Content-Type': 'application/json'},
      body: jsonEncode({'name': name}),
    );
    return _collection(response, 200, 'rename a book collection');
  }

  /// Deletes the collection [id]. Its books stay where they are.
  ///
  /// api: DELETE /api/v1/books/collections/{id}
  static Future<void> deleteCollection(int id) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.replace(path: '$apiBasePath/books/collections/$id'),
    );
    if (response.statusCode != 204 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'delete a book collection');
    }
  }

  /// Lists the books in the collection [id], the oldest added first.
  ///
  /// api: GET /api/v1/books/collections/{id}/books
  static Future<List<Book>> listCollectionBooks(int id) async {
    final response = await instance.authenticatedGet(
      apiBaseUri.replace(path: '$apiBasePath/books/collections/$id/books'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, "list a collection's books");
    }
    final decoded = jsonDecode(response.body);
    return [
      for (final json
          in (decoded is List ? decoded : const <Object?>[])
              .whereType<Map<String, dynamic>>())
        Book.fromJson(json),
    ];
  }

  /// Puts [books] in the collection [id]; a book already in it stays where
  /// it is. Answers the collection with its new count.
  ///
  /// api: POST /api/v1/books/collections/{id}/books
  static Future<BookCollection> addToCollection(
    int id,
    List<Book> books,
  ) async {
    final response = await instance.authenticatedPost(
      apiBaseUri.replace(path: '$apiBasePath/books/collections/$id/books'),
      headers: const {'Content-Type': 'application/json'},
      body: _bookRefs(books),
    );
    return _collection(response, 200, 'add books to a collection');
  }

  /// Takes [books] out of the collection [id], leaving the files alone.
  /// Answers the collection with its new count.
  ///
  /// api: DELETE /api/v1/books/collections/{id}/books
  static Future<BookCollection> removeFromCollection(
    int id,
    List<Book> books,
  ) async {
    final response = await instance.authenticatedDelete(
      apiBaseUri.replace(path: '$apiBasePath/books/collections/$id/books'),
      headers: const {'Content-Type': 'application/json'},
      body: _bookRefs(books),
    );
    return _collection(response, 200, 'remove books from a collection');
  }

  static String _bookRefs(List<Book> books) => jsonEncode({
    'books': [
      for (final b in books)
        {'relPath': b.path, 'deviceSerial': b.deviceSerial},
    ],
  });

  /// The collection a change answered with. A 409 carries the Quark's own
  /// sentence — a name already taken, or a limit reached — which is written
  /// for the reader; any other refusal is its status.
  static BookCollection _collection(
    http.Response response,
    int ok,
    String context,
  ) {
    if (response.statusCode == 409) {
      throwApiError(409, serverErrorText(response.body), context);
    }
    if (response.statusCode != ok) {
      throw ApiException(response.statusCode, context);
    }
    return BookCollection.fromJson(
      jsonDecode(response.body) as Map<String, dynamic>,
    );
  }
}
