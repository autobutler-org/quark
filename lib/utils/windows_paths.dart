/// The two ways folder backup writes a Windows path (#5684). Everything that
/// is kept or compared has `/` between names, as on Linux: `C:/Users/ada`. The
/// system gets the long form, and the person sees the one they know.
library;

final _drive = RegExp(r'^[A-Za-z]:(?=/|$)');

/// Whether [path] is written as [fromWindowsPath] writes one on a drive.
bool isWindowsDrivePath(String path) => _drive.hasMatch(path);

/// [path] as Windows gave it, with `/` between names, no long form's prefix
/// and no `/` at the end. A network path starts with `//`.
String fromWindowsPath(String path) {
  final slashes = path.replaceAll(r'\', '/');
  final short = slashes.startsWith('//?/UNC/')
      ? '//${slashes.substring('//?/UNC/'.length)}'
      : slashes.startsWith('//?/')
      ? slashes.substring('//?/'.length)
      : slashes;
  return short.replaceFirst(RegExp(r'/+$'), '');
}

/// [path], written as [fromWindowsPath] does, in the long form. Windows
/// takes one over 260 characters only that way, and leaves its names as they
/// are, such as one that ends in a dot.
String toWindowsPath(String path) {
  final names = path.replaceAll('/', r'\');
  return names.startsWith(r'\\')
      ? '\\\\?\\UNC\\${names.substring(2)}'
      : '\\\\?\\$names${names.endsWith(':') ? r'\' : ''}';
}

/// [path] as the person knows it: with `\` between names on Windows. A path
/// from another system stays as it is.
String shownPath(String path) =>
    isWindowsDrivePath(path) ? path.replaceAll('/', r'\') : path;
