import 'package:quark/services/demo_photos_service.dart';
import 'package:quark/services/demo_quark.dart';

/// One sample file demo mode's Files shows, and the bundled asset behind it.
typedef DemoFile = ({String path, String asset, int size, DateTime modified});

/// One sample song: its file and the tags Music shows for it.
typedef DemoSong = ({
  DemoFile file,
  String title,
  String artist,
  String album,
  String genre,
  int trackNo,
  int year,
});

/// The bundled samples behind demo mode's Files, Music and Calendar (#5668).
///
/// The photos are the ones [DemoPhotosService] shows, listed here as files in
/// a Photos folder. Everything is an asset or built in code, so reading it
/// never needs a network.
abstract final class DemoLibrary {
  /// The demo account's own folder, which Files opens on.
  static const String home = 'users/$demoUsername';

  /// How long each sample song plays.
  static const int songDurationMs = 24024;

  static const int _songBytes = 144579;

  /// The notes, as Markdown files.
  static final List<DemoFile> notes = List.unmodifiable([
    _file(
      'Welcome.md',
      'notes/welcome.md',
      614,
      DateTime.utc(2025, 10, 12, 10),
    ),
    _file(
      'Notes/Lake trip packing list.md',
      'notes/packing-list.md',
      210,
      DateTime.utc(2025, 6, 12, 19, 30),
    ),
    _file(
      'Notes/Sunday pancakes.md',
      'notes/pancakes.md',
      476,
      DateTime.utc(2025, 9, 7, 8, 45),
    ),
  ]);

  /// The songs, in album order.
  static final List<DemoSong> songs = List.unmodifiable([
    _song('First Light', 'first-light', 'Harbor Mornings', 1),
    _song('Slow Tide', 'slow-tide', 'Harbor Mornings', 2),
    _song('Paper Lanterns', 'paper-lanterns', 'Night Market', 1),
    _song('Evening Train', 'evening-train', 'Night Market', 2),
  ]);

  /// Every sample file.
  static final List<DemoFile> files = List.unmodifiable([
    ...notes,
    for (final photo in DemoPhotosService.photos)
      (
        path: '$home/Photos/${photo.fileName}',
        asset: photo.relPath,
        size: photo.size,
        modified: DateTime.fromMillisecondsSinceEpoch(
          photo.mtime * 1000,
          isUtc: true,
        ),
      ),
    for (final song in songs) song.file,
  ]);

  /// The asset behind the sample file at [path], or null when there is none.
  /// A sample photo's own asset path, which Photos uses, names itself.
  static String? assetFor(String path) {
    final name = path.replaceAll(RegExp(r'^/+'), '');
    for (final file in files) {
      if (file.path == name || file.asset == name) return file.asset;
    }
    return null;
  }

  /// The `asset:` URL a media player opens the sample file at [path] with, or
  /// one that opens nothing when there is no such file.
  static Uri mediaUrl(String path) =>
      Uri.parse('asset:///${assetFor(path) ?? 'missing'}');

  /// The files-relative path behind [url] when it is a bundled demo `asset:`
  /// URL from [mediaUrl], or null otherwise.
  static String? pathForMediaUrl(Uri url) {
    if (url.scheme != 'asset') return null;
    final asset = url.path.replaceAll(RegExp(r'^/+'), '');
    for (final file in files) {
      if (file.asset == asset) return file.path;
    }
    return null;
  }

  /// The calendar around [now]: a few plans this week and next, a weekly class
  /// and a birthday, as `GET /calendar/events` answers them.
  static List<Map<String, Object?>> calendarEvents(DateTime now) {
    final monday = now.day - (now.weekday - DateTime.monday);
    DateTime at(int day, int hour, [int minute = 0]) =>
        DateTime(now.year, now.month, monday + day, hour, minute);
    var id = 0;
    Map<String, Object?> event(
      String title,
      DateTime start,
      DateTime end, {
      String location = '',
      String notes = '',
      bool allDay = false,
      String repeat = '',
    }) => {
      'id': ++id,
      'title': title,
      'location': location,
      'notes': notes,
      // An all-day event is stored as midnight UTC of its local dates.
      'start':
          (allDay
                  ? DateTime.utc(start.year, start.month, start.day)
                  : start.toUtc())
              .toIso8601String(),
      'end': (allDay ? DateTime.utc(end.year, end.month, end.day) : end.toUtc())
          .toIso8601String(),
      'allDay': allDay,
      'repeat': repeat,
      'colorIndex': id % 6,
      'owner': demoUsername,
      'mine': true,
      'forMe': true,
    };
    return [
      event(
        'Pottery class',
        at(-28 + DateTime.tuesday - 1, 18),
        at(-28 + DateTime.tuesday - 1, 19, 30),
        location: 'Community center',
        repeat: 'weekly',
      ),
      event(
        'Coffee with Sam',
        at(0, 9, 30),
        at(0, 10, 15),
        location: 'Corner Cafe',
      ),
      event(
        'Dentist',
        at(2, 14),
        at(2, 14, 45),
        notes: 'Bring the new insurance card.',
      ),
      event('Movie night', at(4, 19), at(4, 21, 30), location: 'Home'),
      event('Lake trip', at(5, 0), at(7, 0), allDay: true),
      event('Book club', at(9, 19), at(9, 20, 30)),
      event('Farmers market', at(12, 8), at(12, 10), location: 'Main Street'),
      event(
        "Grandma's birthday",
        at(15, 0),
        at(16, 0),
        allDay: true,
        repeat: 'yearly',
      ),
    ];
  }

  static DemoFile _file(
    String path,
    String asset,
    int size,
    DateTime modified,
  ) => (
    path: '$home/$path',
    asset: '${DemoPhotosService.assetDir}/$asset',
    size: size,
    modified: modified,
  );

  static DemoSong _song(String title, String file, String album, int trackNo) =>
      (
        file: _file(
          'Music/$album/$title.mp3',
          'music/$file.mp3',
          _songBytes,
          DateTime.utc(2025, 8, 2, 16, trackNo),
        ),
        title: title,
        artist: 'The Demo Trio',
        album: album,
        genre: 'Ambient',
        trackNo: trackNo,
        year: 2025,
      );
}
