import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/trip_controller.dart';
import 'package:quark/models/paginated_photos_response.dart' as wire;
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/trip.dart';

Trip _trip({String name = '', bool hidden = false}) => Trip(
  id: '2025-06-12',
  start: DateTime.utc(2025, 6, 12),
  end: DateTime.utc(2025, 6, 14),
  count: 2,
  coverSerial: '',
  coverRelPath: 'a.jpg',
  name: name,
  place: 'Lisbon, Portugal',
  hidden: hidden,
  photos: const [
    wire.PhotoItem(
      relPath: 'a.jpg',
      fileName: 'a.jpg',
      size: 1,
      mtime: 1,
      serial: '',
    ),
    wire.PhotoItem(
      relPath: 'b.jpg',
      fileName: 'b.jpg',
      size: 1,
      mtime: 1,
      serial: 'sd1',
    ),
  ],
);

void main() {
  test('renames and hides through the account overrides', () async {
    final overrides = <String>[];
    var trip = _trip();
    final controller = TripController(
      tripId: '2025-06-12',
      getTrip: (_) async => trip,
      setOverride: (id, {required name, required hidden}) async {
        overrides.add('$id:$name:$hidden');
        trip = _trip(name: name, hidden: hidden);
      },
    );
    await controller.load();
    expect(controller.title, 'Lisbon, Portugal');
    expect(controller.photos.map((p) => p.id), [':a.jpg', 'sd1:b.jpg']);

    await controller.rename('  Portugal  ');
    expect(controller.title, 'Portugal');

    await controller.setHidden(true);
    expect(overrides, [
      '2025-06-12:Portugal:false',
      '2025-06-12:Portugal:true',
    ]);
    expect(controller.trip?.hidden, isTrue);
  });

  test('saves every photo into a new album and counts failures', () async {
    final added = <String>[];
    final controller = TripController(
      tripId: '2025-06-12',
      getTrip: (_) async => _trip(),
      createAlbum: (name, {parentId}) async => PhotoAlbum(
        id: 7,
        name: name,
        createdAt: DateTime(2025),
        updatedAt: DateTime(2025),
        itemCount: 0,
      ),
      addPhotoToAlbum: (id, {required deviceSerial, required relPath}) async {
        if (relPath == 'b.jpg') throw Exception('refused');
        added.add('$id:$deviceSerial:$relPath');
        return true;
      },
    );
    await controller.load();

    final outcome = await controller.saveAsAlbum('Lisbon');

    expect(added, ['7::a.jpg']);
    expect(outcome.done, 1);
    expect(outcome.failed, 1);
    expect(controller.isBusy, isFalse);
  });
}
