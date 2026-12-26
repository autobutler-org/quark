import 'package:quark/models/book_edit.dart';

/// One book from `GET /api/v1/books` (#4886): the file it is, what it says
/// about itself, and how far the signed-in reader has got in it.
class Book {
  /// Describes the book at [path] on the drive [deviceSerial].
  const Book({
    required this.path,
    required this.fileName,
    this.deviceSerial = '',
    this.deviceName = '',
    this.title = '',
    this.authors = const [],
    this.series = '',
    this.seriesIndex = 0,
    this.size = 0,
    this.mtime = 0,
    this.format = '',
    this.type = '',
    this.hasCover = false,
    this.coverVersion = '',
    this.progress = 0,
    this.finished = false,
    this.lastRead,
  });

  /// Reads one entry of the listing.
  factory Book.fromJson(Map<String, dynamic> json) => Book(
    path: (json['relPath']?.toString() ?? '').replaceAll(
      RegExp(r'^/+|/+$'),
      '',
    ),
    fileName: json['fileName']?.toString() ?? '',
    deviceSerial: json['deviceSerial']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    authors: [
      for (final a in (json['authors'] as List?) ?? const [])
        if (a.toString().isNotEmpty) a.toString(),
    ],
    series: json['series']?.toString() ?? '',
    seriesIndex: (json['seriesIndex'] as num?)?.toDouble() ?? 0,
    size: (json['size'] as num?)?.toInt() ?? 0,
    mtime: (json['mtime'] as num?)?.toInt() ?? 0,
    format: json['format']?.toString() ?? '',
    type: json['type']?.toString() ?? '',
    hasCover: json['hasCover'] == true,
    coverVersion: json['coverVersion']?.toString() ?? '',
    progress: ((json['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
    finished: json['finished'] == true,
    lastRead: DateTime.tryParse(json['lastRead']?.toString() ?? ''),
  );

  /// The book's path under its drive's files root, without leading or
  /// trailing slashes.
  final String path;

  /// The book's file name, the title when it has none of its own.
  final String fileName;

  /// The drive the book is on; empty for the internal drive.
  final String deviceSerial;

  /// The drive's name, set only when the books span more than one drive
  /// (#3980); empty otherwise.
  final String deviceName;

  /// The title the book gives itself; empty when it gives none.
  final String title;

  /// Its authors, in the book's order.
  final List<String> authors;

  /// The series the book belongs to; empty for none.
  final String series;

  /// Its number in [series]; 0 for none.
  final double seriesIndex;

  /// The file's size in bytes.
  final int size;

  /// The file's last modification time in Unix seconds, for offline staleness
  /// detection (#4920).
  final int mtime;

  /// `epub`, `pdf`, `fb2`, `mobi`, `azw3`, `azw`, `cbz`, `cbr`, `cb7`, `cbt`,
  /// `txt`, or `audiobook`.
  final String format;

  /// `file` or `folder` (multi-file folder audiobook).
  final String type;

  /// Whether the book index found a cover for it.
  final bool hasCover;

  /// Which picture the cover is when someone chose one (#5229); empty for the
  /// book's own.
  final String coverVersion;

  /// How far the signed-in reader has got, 0 to 1.
  final double progress;

  /// Whether the signed-in reader has finished it.
  final bool finished;

  /// When the signed-in reader last saved a place in the book; null when
  /// they never opened it.
  final DateTime? lastRead;

  /// Whether the reader has opened the book and not finished it: a book
  /// for the Continue reading shelf (#4891).
  bool get inProgress => lastRead != null && !finished;

  /// What to call the book: its own title, or its file name.
  String get displayTitle => title.isNotEmpty ? title : fileName;

  /// Whether the book is a PDF.
  bool get isPdf =>
      format == 'pdf' ||
      (format.isEmpty && fileName.toLowerCase().endsWith('.pdf'));

  /// Whether the book is a plain-text (`.txt`) file read as a book (#4911).
  bool get isText =>
      format == 'txt' ||
      (format.isEmpty && fileName.toLowerCase().endsWith('.txt'));

  /// Whether the book is a comic archive (`.cbz`, `.cbr`, `.cb7`, or `.cbt`).
  bool get isComic {
    if (format == 'cbz' ||
        format == 'cbr' ||
        format == 'cb7' ||
        format == 'cbt') {
      return true;
    }
    if (format.isNotEmpty) return false;
    final lower = fileName.toLowerCase();
    return lower.endsWith('.cbz') ||
        lower.endsWith('.cbr') ||
        lower.endsWith('.cb7') ||
        lower.endsWith('.cbt');
  }

  /// Whether the book is an audiobook (single-file `.m4b` or audiobook folder).
  bool get isAudiobook => format == 'audiobook';

  /// Whether the book is backed by a folder rather than a single file.
  bool get isFolder => type == 'folder';

  /// The book's name in keys: its path on the internal drive, and
  /// `<serial>_<path>` on any other, as the Books rows were keyed before
  /// (#3712), so existing Probe scripts keep working.
  String get key => deviceSerial.isEmpty ? path : '${deviceSerial}_$path';

  /// The folder the book is in under its drive's files root; empty for the
  /// top folder.
  String get folder {
    final slash = path.lastIndexOf('/');
    return slash < 0 ? '' : path.substring(0, slash);
  }

  /// The drive's name in the Books filters (#4892): its serial, or
  /// `internal` for the internal drive.
  String get driveId => deviceSerial.isEmpty ? 'internal' : deviceSerial;

  /// This book as [edit] says it reads (#5228) and looks (#5229).
  Book withEdit(BookEdit edit) => Book(
    path: path,
    fileName: fileName,
    deviceSerial: deviceSerial,
    deviceName: deviceName,
    title: edit.current.title,
    authors: edit.current.authors,
    series: edit.current.series,
    seriesIndex: edit.current.seriesNumber,
    size: size,
    mtime: mtime,
    format: format,
    type: type,
    hasCover: edit.hasCover,
    coverVersion: edit.coverVersion,
    progress: progress,
    finished: finished,
    lastRead: lastRead,
  );

  /// This book, said to be on the drive called [name].
  Book onDrive(String name) => Book(
    path: path,
    fileName: fileName,
    deviceSerial: deviceSerial,
    deviceName: name,
    title: title,
    authors: authors,
    series: series,
    seriesIndex: seriesIndex,
    size: size,
    mtime: mtime,
    format: format,
    type: type,
    hasCover: hasCover,
    coverVersion: coverVersion,
    progress: progress,
    finished: finished,
    lastRead: lastRead,
  );
}
