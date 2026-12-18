import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What a file is, as far as picking a viewer goes.
///
/// This is the client's one extension table: every viewer-routing decision —
/// opening a row, a deep link, an archive entry, a thumbnail — reads it. The
/// server's `fileType` is a hint for older clients and is not consulted, so a
/// new viewer never needs a backend release (#1829).
enum FileKind {
  qdoc,
  qsheet,
  qslide,
  text,
  code,
  image,
  svg,
  video,
  audio,
  pdf,
  docx,
  slideshow,
  epub,
  cbz,
  xlsx,
  csv,
  archive,
  generic,
}

/// The word a person would use for [kind]: what the file list's Kind column
/// shows and sorts by (#1565).
String fileKindLabel(FileKind kind) => switch (kind) {
  FileKind.qdoc || FileKind.docx => 'Document',
  FileKind.qsheet || FileKind.xlsx || FileKind.csv => 'Spreadsheet',
  FileKind.qslide => 'Slideshow',
  FileKind.text => 'Text',
  FileKind.code => 'Code',
  FileKind.image || FileKind.svg => 'Image',
  FileKind.video => 'Video',
  FileKind.audio => 'Audio',
  FileKind.pdf => 'PDF',
  FileKind.slideshow => 'Presentation',
  FileKind.epub => 'Book',
  FileKind.cbz => 'Comic',
  FileKind.archive => 'Archive',
  FileKind.generic => 'File',
};

/// The glyph `QuarkFileIcon` draws for a file of [kind]: the one place the
/// app's kinds meet the package's glyphs, so a file's icon always agrees with
/// the viewer it opens in (#3730).
QuarkFileKind fileIconKind(FileKind kind) => switch (kind) {
  FileKind.qdoc => QuarkFileKind.qdoc,
  FileKind.qsheet => QuarkFileKind.qsheet,
  FileKind.qslide => QuarkFileKind.qslide,
  FileKind.image || FileKind.svg => QuarkFileKind.image,
  FileKind.video => QuarkFileKind.video,
  FileKind.audio => QuarkFileKind.audio,
  FileKind.pdf => QuarkFileKind.pdf,
  FileKind.docx => QuarkFileKind.document,
  FileKind.xlsx || FileKind.csv => QuarkFileKind.spreadsheet,
  FileKind.slideshow => QuarkFileKind.presentation,
  FileKind.archive => QuarkFileKind.archive,
  FileKind.text ||
  FileKind.code ||
  FileKind.epub ||
  FileKind.cbz ||
  FileKind.generic => QuarkFileKind.generic,
};

/// The glyph for the entry called [name]: a folder when [isDir], otherwise
/// its [fileIconKind].
QuarkFileKind fileIconKindForName(String name, {bool isDir = false}) =>
    isDir ? QuarkFileKind.folder : fileIconKind(fileKindForName(name));

/// The lowercase extension of [name], dot included, or `''` when it has none.
String fileExtension(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? '' : name.substring(dot).toLowerCase();
}

/// Classifies [name] by its extension.
FileKind fileKindForName(String name) {
  if (name.toLowerCase().endsWith('.fb2.zip')) {
    return FileKind.epub;
  }
  return _kindByExtension[fileExtension(name)] ?? FileKind.generic;
}

/// Extensions of files people write prose in. Narrower than [FileKind.text] on
/// purpose: a `.log` or `.env` file is text, but underlining its tokens as
/// misspellings would be noise.
const proseExtensions = {'.txt', '.md', '.markdown', '.rst'};

/// Whether [name] is a file people write prose in, and so worth spell checking.
bool isProseFile(String name) => proseExtensions.contains(fileExtension(name));

/// Audio extensions whose embedded metadata tags Quark can edit in place
/// (#4370): MP3 (ID3v2), FLAC, Ogg/Opus (Vorbis comments), and M4A/M4B (MP4
/// atoms).
const editableAudioTagExtensions = {
  '.mp3',
  '.flac',
  '.ogg',
  '.opus',
  '.m4a',
  '.m4b',
};

/// Whether Quark supports editing the embedded audio tags of [name].
bool isEditableAudioTagFile(String name) =>
    editableAudioTagExtensions.contains(fileExtension(name));

/// A tooltip explaining why embedded tags cannot be edited for [name], or null
/// when [name] is an editable audio format.
String? audioTagEditDisabledReason(String name) {
  if (isEditableAudioTagFile(name)) return null;
  final ext = fileExtension(name);
  if (ext.length > 1) {
    final label = ext.substring(1).toUpperCase();
    return 'Tag editing is not supported for $label files';
  }
  return 'Tag editing is not supported for this audio format';
}

/// Image extensions the server's thumbnail endpoint can decode. Narrower than
/// [FileKind.image] on purpose: JPEG XL has no decoder anywhere, so its rows
/// keep the plain icon. TIFF, BMP and AVIF (#4201) are decoded on the server,
/// an oversized TIFF at a reduced size (#4199), and every camera RAW from the
/// JPEG preview it carries (#4198).
const thumbnailImageExtensions = {
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.webp',
  '.heic',
  '.heif',
  '.tif',
  '.tiff',
  '.bmp',
  '.avif',
  ...rawImageExtensions,
};

/// Image extensions `Image.memory` decodes on every platform without a server
/// round trip. Inside an archive, any other image previews only when the Quark
/// sends back a JPEG of it (#1851).
const clientDecodedImageExtensions = {'.png', '.jpg', '.jpeg', '.gif', '.webp'};

/// HEIC and HEIF, which neither `Image.memory` nor the Quark decodes (#2382):
/// a viewer shows the thumbnail a client rendered and the Quark stored.
const heicImageExtensions = {'.heic', '.heif'};

/// Every camera RAW extension: storageutil's RAW list in Go, mirrored (#4200).
/// The Quark converts each to a JPEG for the viewer.
const rawImageExtensions = {
  '.raw',
  '.cr2',
  '.cr3',
  '.nef',
  '.nrw',
  '.arw',
  '.srf',
  '.sr2',
  '.orf',
  '.rw2',
  '.pef',
  '.dng',
  '.raf',
  '.rwl',
  '.x3f',
  '.3fr',
  '.iiq',
  '.erf',
  '.mrw',
  '.srw',
  '.kdc',
  '.dcr',
  '.mos',
};

/// Image extensions `Image.memory` cannot decode, so the client asks the
/// server for a JPEG instead (`?format=jpeg`, #1567): TIFF, BMP, AVIF (#4201)
/// and every camera RAW. HEIC is not among them: see [heicImageExtensions].
const serverConvertedImageExtensions = {
  '.tiff',
  '.tif',
  '.bmp',
  '.avif',
  ...rawImageExtensions,
};

/// Images nothing decodes yet: not the Quark, so there is no thumbnail and no
/// JPEG to ask for, and not `Image.memory` on every platform. JPEG XL is the
/// one left (#4653); the Quark decodes AVIF since #4201. It is listed in
/// Photos and Files all the same; a tile says the format has no preview, and
/// the viewer shows the file where the platform happens to decode it and says
/// it cannot where it does not.
const undecodedImageExtensions = {'.jxl'};

/// Every extension [fileKindForName] knows, for tests that walk the table.
@visibleForTesting
Iterable<String> get knownFileExtensions => _kindByExtension.keys;

const _kindByExtension = {
  '.qdoc': FileKind.qdoc,
  '.qsheet': FileKind.qsheet,
  '.qslide': FileKind.qslide,
  '.pdf': FileKind.pdf,
  '.docx': FileKind.docx,
  // The other formats the document viewer reads (#3265).
  '.docm': FileKind.docx,
  '.odt': FileKind.docx,
  '.rtf': FileKind.docx,
  // Presentation formats: PowerPoint (.pptx, .pptm, .ppsx) opens in the
  // read-only presentation viewer (#3268); .odp is classified as a slideshow
  // (#3275) and stays on the generic viewer with document properties until
  // backend ODP slide preview (#3274) lands. Legacy binary .ppt has no reader
  // and stays generic.
  '.pptx': FileKind.slideshow,
  '.pptm': FileKind.slideshow,
  '.ppsx': FileKind.slideshow,
  '.odp': FileKind.slideshow,
  '.epub': FileKind.epub,
  // FictionBook files, plain or zipped (#4908). `.fb2.zip` is handled before
  // `.zip` in [fileKindForName].
  '.fb2': FileKind.epub,
  '.fbz': FileKind.epub,
  // Kindle books the book reader opens (#4907).
  '.mobi': FileKind.epub,
  '.azw3': FileKind.epub,
  '.azw': FileKind.epub,
  '.cbz': FileKind.cbz,
  // The other comic book archive formats (#4910).
  '.cbr': FileKind.cbz,
  '.cb7': FileKind.cbz,
  '.cbt': FileKind.cbz,
  // .xlsm is .xlsx with macros attached. The legacy binary .xls is not OOXML
  // and has no reader, so it stays generic (#1741).
  '.xlsx': FileKind.xlsx,
  '.xlsm': FileKind.xlsx,
  '.csv': FileKind.csv,
  // SVG is XML, not a raster codec, so it needs SvgPicture (#1806).
  '.svg': FileKind.svg,
  '.png': FileKind.image,
  '.jpg': FileKind.image,
  '.jpeg': FileKind.image,
  '.gif': FileKind.image,
  '.heic': FileKind.image,
  '.heif': FileKind.image,
  '.webp': FileKind.image,
  '.bmp': FileKind.image,
  '.tiff': FileKind.image,
  '.tif': FileKind.image,
  '.avif': FileKind.image,
  // Nothing decodes JPEG XL yet: see [undecodedImageExtensions].
  '.jxl': FileKind.image,
  // Raw camera formats: every one of [rawImageExtensions].
  '.raw': FileKind.image,
  '.cr2': FileKind.image,
  '.cr3': FileKind.image,
  '.nef': FileKind.image,
  '.nrw': FileKind.image,
  '.arw': FileKind.image,
  '.srf': FileKind.image,
  '.sr2': FileKind.image,
  '.orf': FileKind.image,
  '.rw2': FileKind.image,
  '.pef': FileKind.image,
  '.dng': FileKind.image,
  '.raf': FileKind.image,
  '.rwl': FileKind.image,
  '.x3f': FileKind.image,
  '.3fr': FileKind.image,
  '.iiq': FileKind.image,
  '.erf': FileKind.image,
  '.mrw': FileKind.image,
  '.srw': FileKind.image,
  '.kdc': FileKind.image,
  '.dcr': FileKind.image,
  '.mos': FileKind.image,
  '.mp3': FileKind.audio,
  '.wav': FileKind.audio,
  '.flac': FileKind.audio,
  '.aac': FileKind.audio,
  '.ogg': FileKind.audio,
  '.m4a': FileKind.audio,
  '.m4b': FileKind.audio,
  '.wma': FileKind.audio,
  '.opus': FileKind.audio,
  '.mp4': FileKind.video,
  '.m4v': FileKind.video,
  '.webm': FileKind.video,
  '.ogv': FileKind.video,
  '.avi': FileKind.video,
  '.mov': FileKind.video,
  '.mkv': FileKind.video,
  '.wmv': FileKind.video,
  '.flv': FileKind.video,
  '.3gp': FileKind.video,
  '.3g2': FileKind.video,
  '.mpeg': FileKind.video,
  '.mpg': FileKind.video,
  // MPEG transport stream, not TypeScript (.tsx is code).
  '.ts': FileKind.video,
  '.zip': FileKind.archive,
  '.rar': FileKind.archive,
  '.tar': FileKind.archive,
  '.gz': FileKind.archive,
  '.tgz': FileKind.archive,
  '.7z': FileKind.archive,
  // Compressed tars under their short names (.tar.zst and the like end in the
  // bare stream extension), bare compressed streams, comic book archives, and
  // zips under another name. Mirrors storageutil's archive table (#3232).
  '.bz2': FileKind.archive,
  '.tbz2': FileKind.archive,
  '.tbz': FileKind.archive,
  '.xz': FileKind.archive,
  '.txz': FileKind.archive,
  '.zst': FileKind.archive,
  '.tzst': FileKind.archive,
  '.jar': FileKind.archive,
  '.apk': FileKind.archive,
  '.whl': FileKind.archive,
  '.txt': FileKind.text,
  '.md': FileKind.text,
  '.markdown': FileKind.text,
  '.rst': FileKind.text,
  '.log': FileKind.text,
  '.env': FileKind.text,
  '.json': FileKind.code,
  '.yaml': FileKind.code,
  '.yml': FileKind.code,
  '.toml': FileKind.code,
  '.xml': FileKind.code,
  '.ini': FileKind.code,
  '.cfg': FileKind.code,
  '.conf': FileKind.code,
  '.html': FileKind.code,
  '.htm': FileKind.code,
  '.css': FileKind.code,
  '.scss': FileKind.code,
  '.sass': FileKind.code,
  '.less': FileKind.code,
  '.js': FileKind.code,
  '.mjs': FileKind.code,
  '.cjs': FileKind.code,
  '.jsx': FileKind.code,
  '.tsx': FileKind.code,
  '.go': FileKind.code,
  '.c': FileKind.code,
  '.h': FileKind.code,
  '.cpp': FileKind.code,
  '.cc': FileKind.code,
  '.cxx': FileKind.code,
  '.hpp': FileKind.code,
  '.cs': FileKind.code,
  '.rs': FileKind.code,
  '.zig': FileKind.code,
  '.java': FileKind.code,
  '.kt': FileKind.code,
  '.kts': FileKind.code,
  '.scala': FileKind.code,
  '.groovy': FileKind.code,
  '.py': FileKind.code,
  '.rb': FileKind.code,
  '.php': FileKind.code,
  '.lua': FileKind.code,
  '.perl': FileKind.code,
  '.pl': FileKind.code,
  '.sh': FileKind.code,
  '.bash': FileKind.code,
  '.zsh': FileKind.code,
  '.fish': FileKind.code,
  '.swift': FileKind.code,
  '.dart': FileKind.code,
  '.m': FileKind.code,
  '.sql': FileKind.code,
  '.graphql': FileKind.code,
  '.gql': FileKind.code,
  '.tf': FileKind.code,
  '.hcl': FileKind.code,
  '.dockerfile': FileKind.code,
  '.makefile': FileKind.code,
  '.lisp': FileKind.code,
  '.cl': FileKind.code,
  '.scm': FileKind.code,
  '.clj': FileKind.code,
  '.cljs': FileKind.code,
  '.ex': FileKind.code,
  '.exs': FileKind.code,
  '.erl': FileKind.code,
  '.hrl': FileKind.code,
};
