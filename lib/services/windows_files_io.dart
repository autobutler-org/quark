// cspell:ignore DATAW

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:quark/utils/windows_paths.dart';

/// One file or folder as a Windows folder lists it (#5684). Nothing was
/// opened to know this, so a file that is only in OneDrive was not
/// downloaded.
class WindowsEntry {
  /// Creates an entry.
  const WindowsEntry({
    required this.name,
    required this.attributes,
    this.reparseTag = 0,
    this.size = 0,
    this.modified = 0,
  });

  /// The name, in the case the folder has it.
  final String name;

  /// The `FILE_ATTRIBUTE_*` flags.
  final int attributes;

  /// What kind of reparse point it is, when it is one.
  final int reparseTag;

  /// The size in bytes.
  final int size;

  /// When it last changed, in microseconds since 1970.
  final int modified;

  static const int _hidden = 0x2;
  static const int _directory = 0x10;
  static const int _reparsePoint = 0x400;

  /// `OFFLINE`, `RECALL_ON_OPEN` and `RECALL_ON_DATA_ACCESS`.
  static const int _recalls = 0x1000 | 0x40000 | 0x400000;

  /// The bit of a reparse tag that says it stands for another file or folder,
  /// as a link and a junction do. OneDrive's own tag, which files that are on
  /// the computer have too, does not.
  static const int _nameSurrogate = 0x20000000;

  /// Whether it has the hidden attribute.
  bool get isHidden => attributes & _hidden != 0;

  /// Whether it leads to another place.
  bool get isLink =>
      attributes & _reparsePoint != 0 && reparseTag & _nameSurrogate != 0;

  /// Whether reading its content would download it.
  bool get isCloudOnly => attributes & _recalls != 0;

  /// What it is.
  FileSystemEntityType get type => isLink
      ? FileSystemEntityType.link
      : attributes & _directory != 0
      ? FileSystemEntityType.directory
      : FileSystemEntityType.file;
}

/// Lists folders through the Win32 API (#5684). `dart:io` takes every OneDrive
/// file for a link, and does not say which of them are only in the cloud.
///
/// Paths are written as [fromWindowsPath] writes them.
abstract final class WindowsFiles {
  /// What is in the folder at [path], or null when it can't be read to the
  /// end.
  static List<WindowsEntry>? list(String path) => _search('$path/*');

  /// What is at [path], null when nothing is or its name there differs from
  /// the one asked for, if only by case. Windows itself finds it either way.
  static WindowsEntry? find(String path) {
    final name = path.substring(path.lastIndexOf('/') + 1);
    // More than one in a folder that tells upper and lower case apart.
    return _search(path)?.where((entry) => entry.name == name).firstOrNull;
  }

  /// [find] for [inside], a path in [folder], with the names of the folders
  /// on the way compared as well.
  static WindowsEntry? findIn(String folder, String inside) {
    var path = folder;
    WindowsEntry? entry;
    for (final name in inside.split('/')) {
      path = '$path/$name';
      entry = find(path);
      if (entry == null) return null;
    }
    return entry;
  }

  static const int _fileNotFound = 2;
  static const int _noMoreFiles = 18;

  static List<WindowsEntry>? _search(String pattern) => using((arena) {
    final data = arena<_FindData>();
    // Looked up before the first call that can fail: looking it up would
    // overwrite the error.
    _getLastError();
    final search = _findFirst(
      toWindowsPath(pattern).toNativeUtf16(allocator: arena),
      _infoBasic,
      data,
      0,
      nullptr,
      _largeFetch,
    );
    if (search == _invalidHandle) {
      // The top folder of an empty drive does not even list itself.
      return _getLastError() == _fileNotFound ? [] : null;
    }
    try {
      final entries = <WindowsEntry>[];
      do {
        final entry = data.ref.entry;
        if (entry.name != '.' && entry.name != '..') entries.add(entry);
      } while (_findNext(search, data) != 0);
      final error = _getLastError();
      // A folder read halfway, as on a drive that is pulled out, must not
      // pass for one whose other files are gone.
      return error == _noMoreFiles || error == 0 ? entries : null;
    } finally {
      _findClose(search);
    }
  });

  /// Leaves out the short names nobody asked for.
  static const int _infoBasic = 1;
  static const int _largeFetch = 2;
  static const int _invalidHandle = -1;

  static final _kernel32 = DynamicLibrary.open('kernel32.dll');
  static final _findFirst = _kernel32
      .lookupFunction<
        IntPtr Function(
          Pointer<Utf16>,
          Int32,
          Pointer<_FindData>,
          Int32,
          Pointer<Void>,
          Uint32,
        ),
        int Function(
          Pointer<Utf16>,
          int,
          Pointer<_FindData>,
          int,
          Pointer<Void>,
          int,
        )
      >('FindFirstFileExW');
  static final _findNext = _kernel32
      .lookupFunction<
        Int32 Function(IntPtr, Pointer<_FindData>),
        int Function(int, Pointer<_FindData>)
      >('FindNextFileW');
  static final _findClose = _kernel32
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('FindClose');
  static final _getLastError = _kernel32
      .lookupFunction<Uint32 Function(), int Function()>(
        'GetLastError',
        isLeaf: true,
      );
}

/// 1970 in the 100 nanosecond steps since 1601 that Windows counts.
const int _epoch = 116444736000000000;

/// `WIN32_FIND_DATAW`.
final class _FindData extends Struct {
  @Uint32()
  external int attributes;

  /// When it was made, last read and last written, each as a low and a high
  /// half.
  @Array(6)
  external Array<Uint32> times;

  @Uint32()
  external int sizeHigh;

  @Uint32()
  external int sizeLow;

  @Uint32()
  external int reparseTag;

  @Uint32()
  external int reserved;

  @Array(260)
  external Array<Uint16> name;

  @Array(14)
  external Array<Uint16> shortName;

  WindowsEntry get entry => WindowsEntry(
    name: String.fromCharCodes([
      for (var i = 0; i < 260 && name[i] != 0; i++) name[i],
    ]),
    attributes: attributes,
    reparseTag: reparseTag,
    size: sizeHigh << 32 | sizeLow,
    modified: ((times[5] << 32 | times[4]) - _epoch) ~/ 10,
  );
}
