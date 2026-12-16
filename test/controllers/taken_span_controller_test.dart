import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;

/// The photos taken in a span (#4830): a span still to come never asks, a
/// past one asks for its own times, pages through, and finds videos.
wire.PhotoItem _item(String name, {bool video = false}) => wire.PhotoItem(
  relPath: 'Camera/$name',
  fileName: name,
  size: 1,
  mtime: 0,
  serial: '',
  isVideo: video,
);

class _Fake {
  final asks = <(DateTime, DateTime, int, int)>[];
  List<wire.PhotoItem> library = [];

  Future<wire.PaginatedPhotosResponse> getPhotos(
    DateTime from,
    DateTime to, {
    int offset = 0,
    int limit = 50,
  }) async {
    asks.add((from, to, offset, limit));
    return wire.PaginatedPhotosResponse(
      photos: library.skip(offset).take(limit).toList(),
      total: library.length,
      offset: offset,
      limit: limit,
    );
  }

  TakenSpanController controller(DateTime from, DateTime to, {int page = 2}) =>
      TakenSpanController(
        from: from,
        to: to,
        pageSize: page,
        now: () => DateTime(2026, 1, 1),
        getPhotos: getPhotos,
        downloadBytes: (path, {serial}) async => Uint8List(1),
        thumbnailUrl: (path, {serial, size}) => Uri.parse('thumb:$path'),
        mediaUrl: (path, {serial}) => Uri.parse('media:$path'),
      );
}

void main() {
  test('a span still to come never asks', () async {
    final fake = _Fake()..library = [_item('a.jpg')];
    final span = fake.controller(DateTime(2026, 2, 1), DateTime(2026, 2, 2));
    await span.load();
    expect(span.hasStarted, isFalse);
    expect(fake.asks, isEmpty);
    expect(span.photos, isEmpty);
  });

  test('a past span asks for its own times and pages through', () async {
    final from = DateTime(2025, 6, 14, 15);
    final to = DateTime(2025, 6, 14, 17);
    final fake = _Fake()
      ..library = [
        _item('a.jpg'),
        _item('b.jpg'),
        _item('clip.mp4', video: true),
      ];
    final span = fake.controller(from, to);
    await span.load();
    expect(fake.asks.single, (from, to, 0, 2));
    expect(span.photos.map((p) => p.name), ['a.jpg', 'b.jpg']);
    expect(span.total, 3);
    expect(span.hasMore, isTrue);

    await span.loadMore();
    expect(fake.asks.last, (from, to, 2, 2));
    expect(span.photos.map((p) => p.name), ['a.jpg', 'b.jpg', 'clip.mp4']);
    expect(span.hasMore, isFalse);

    expect(span.videoAt(0), isNull);
    expect(span.videoAt(2)?.url, Uri.parse('media:Camera/clip.mp4'));
    expect(span.photos[2].isVideo, isTrue);
    final (bytes, name, relPath, serial) = await span.loadPhotoAt(2);
    expect(
      (bytes, name, relPath, serial),
      (null, 'clip.mp4', 'Camera/clip.mp4', null),
    );
    expect(
      span.thumbnailUrl(span.photos.first.id),
      Uri.parse('thumb:Camera/a.jpg'),
    );
  });

  test('a failed ask keeps the error and no photos', () async {
    final span = TakenSpanController(
      from: DateTime(2025),
      to: DateTime(2025, 2),
      now: () => DateTime(2026),
      getPhotos: (from, to, {offset = 0, limit = 50}) async =>
          throw Exception('offline'),
    );
    await span.load();
    expect(span.error, isNotNull);
    expect(span.photos, isEmpty);
    expect(span.isLoading, isFalse);
  });
}
