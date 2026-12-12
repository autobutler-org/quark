import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/look_back_controller.dart';
import 'package:quark/models/look_back.dart';
import 'package:quark/models/paginated_photos_response.dart';

LookBackPhoto _photo(String path, int yearsAgo) => LookBackPhoto(
  photo: PhotoItem(
    relPath: path,
    fileName: path.split('/').last,
    size: 1,
    mtime: 1,
    serial: '',
  ),
  yearsAgo: yearsAgo,
);

/// The look-back in Photos and its switch in Settings (#3497).
void main() {
  LookBackController controller({
    LookBackResponse? response,
    Object? dismissError,
    List<String>? dismissed,
    List<bool>? saved,
    bool enabled = true,
  }) => LookBackController(
    getLookBack: () async =>
        response ??
        LookBackResponse(
          enabled: true,
          photos: [_photo('a.jpg', 1), _photo('b.jpg', 1), _photo('c.jpg', 3)],
        ),
    dismissPhoto: ({required relPath, serial = ''}) async {
      if (dismissError != null) throw dismissError;
      dismissed?.add(relPath);
    },
    getEnabled: () async => enabled,
    saveEnabled: (on) async => saved?.add(on),
    downloadFileBytes: (path, {serial}) async => Uint8List.fromList([1]),
    thumbnailUrl: (path, {serial}) => Uri.parse('https://quark/$path'),
  );

  test('groups the photos by year, the most recent first', () async {
    final c = controller();
    await c.load();

    expect(c.isVisible, isTrue);
    expect([for (final y in c.years) y.yearsAgo], [1, 3]);
    expect([for (final p in c.years.first.photos) p.name], ['a.jpg', 'b.jpg']);
    expect(c.thumbnailUrl(':c.jpg'), Uri.parse('https://quark/c.jpg'));
    final (bytes, name, relPath, _) = await c.loadPhotoAt(2);
    expect(bytes, [1]);
    expect((name, relPath), ('c.jpg', 'c.jpg'));
  });

  test('a look-back turned off shows nothing', () async {
    final c = controller(
      response: LookBackResponse(enabled: false, photos: [_photo('a.jpg', 1)]),
    );
    await c.load();

    expect(c.enabled, isFalse);
    expect(c.photos, isEmpty);
    expect(c.isVisible, isFalse);
  });

  test('dismissing drops the photo and tells the Quark', () async {
    final dismissed = <String>[];
    final c = controller(dismissed: dismissed);
    await c.load();
    await c.dismiss(':b.jpg');

    expect(dismissed, ['b.jpg']);
    expect([for (final p in c.photos) p.photo.relPath], ['a.jpg', 'c.jpg']);
  });

  test('a failed dismissal puts the photo back', () async {
    final c = controller(dismissError: Exception('offline'));
    await c.load();

    await expectLater(c.dismiss(':b.jpg'), throwsException);
    expect(
      [for (final p in c.photos) p.photo.relPath],
      ['a.jpg', 'b.jpg', 'c.jpg'],
    );
  });

  test('the Settings switch reads and saves the account choice', () async {
    final saved = <bool>[];
    final c = controller(enabled: false, saved: saved);
    expect(c.hasLoadedSetting, isFalse);
    await c.loadSetting();
    expect((c.hasLoadedSetting, c.enabled), (true, false));

    await c.setEnabled(true);
    expect(saved, [true]);
    expect(c.enabled, isTrue);
  });

  test('reads the endpoint JSON', () {
    final response = LookBackResponse.fromJson({
      'enabled': true,
      'total': 1,
      'photos': [
        {
          'relPath': 'x.jpg',
          'fileName': 'x.jpg',
          'serial': 'usb',
          'yearsAgo': 2,
          'sameDay': true,
        },
      ],
    });
    final photo = response.photos.single;
    expect((photo.yearsAgo, photo.sameDay, photo.id), (2, true, 'usb:x.jpg'));
  });
}
