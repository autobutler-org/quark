// cspell:ignore crdownload opdownload pycache pyvenv venv CACHEDIR lsystem davfs gvfsd macfuse webdav
// cspell:ignore perflogs programdata

/// Which files and folders a computer's backup passes over (#5574), by name:
/// the table under "What is skipped" in `docs/design/computer-backup.md`.
/// The rules are the same for every folder and are not settings.
library;

import 'package:quark/utils/windows_paths.dart';

/// Extensions of a download that has not finished. The file is copied when it
/// gets its real name.
const _unfinished = [
  '.part',
  '.partial',
  '.crdownload',
  '.download',
  '.opdownload',
  '.!ut',
  '.aria2',
];

/// Folders that tools fill and can always fill again.
const _rebuildable = {'node_modules', '__pycache__'};

/// Folders that are rebuildable only when they hold their tool's marker file,
/// since a person may well name a folder "target".
const _rebuildableWithMarker = {'target': 'CACHEDIR.TAG', 'venv': 'pyvenv.cfg'};

/// Whether a file or folder called [name] is hidden, which keeps out keys,
/// tokens and settings.
bool isHiddenName(String name) => name.startsWith('.');

/// Whether [name] is what macOS 13 and earlier leave in place of a file that is
/// only in iCloud: `.report.pdf.icloud` for `report.pdf`.
bool isCloudPlaceholder(String name) =>
    name.length > '..icloud'.length &&
    name.startsWith('.') &&
    name.endsWith('.icloud');

/// Whether a file called [name] is one nobody would miss: an unfinished
/// download, or a temporary file an app cleans up itself.
bool isTemporaryName(String name) {
  final lower = name.toLowerCase();
  return _unfinished.any(lower.endsWith) ||
      lower.startsWith(r'~$') ||
      lower.endsWith('~') ||
      lower.endsWith('.tmp') ||
      lower.endsWith('.swp') ||
      lower == 'thumbs.db' ||
      lower == 'desktop.ini';
}

/// Whether a folder called [name] holds only files a tool makes again.
/// [hasFile] says whether it holds a file with the given name.
bool isRebuildableFolder(String name, bool Function(String file) hasFile) {
  if (_rebuildable.contains(name)) return true;
  final marker = _rebuildableWithMarker[name];
  return marker != null && hasFile(marker);
}

/// Folders of the Linux or macOS system. Everything inside one is the system's too.
const _systemFolders = [
  '/Applications',
  '/Library',
  '/System',
  '/bin',
  '/boot',
  '/dev',
  '/etc',
  '/lib',
  '/lib32',
  '/lib64',
  '/lost+found',
  '/nix',
  '/opt',
  '/private',
  '/proc',
  '/root',
  '/run',
  '/sbin',
  '/snap',
  '/srv',
  '/sys',
  '/tmp',
  '/usr',
  '/var',
];

/// Folders of the Windows system, at the top of a drive.
const _windowsSystemFolders = {
  r'$recycle.bin',
  'perflogs',
  'program files',
  'program files (x86)',
  'programdata',
  'recovery',
  'system volume information',
  'windows',
};

/// Whether [path] is [folder] or inside it.
bool isWithin(String path, String folder) =>
    path == folder || folder == '/' || path.startsWith('$folder/');

/// Whether [path] is the system's, or a folder that only holds other drives.
/// A drive under `/run/media/<person>`, `/media/<person>`, `/mnt` or
/// `/Volumes` is not, and neither is one with a letter.
bool isSystemFolder(String path) {
  final names = path.split('/').where((name) => name.isNotEmpty).toList();
  if (isWindowsDrivePath(path)) {
    return switch (names) {
      [_, final top] when top.toLowerCase() == 'users' => true,
      [_, final top, ...] => _windowsSystemFolders.contains(top.toLowerCase()),
      _ => false,
    };
  }
  return switch (names) {
    [] => true,
    ['run', 'media', _, _, ...] => false,
    ['media' || 'mnt' || 'home' || 'Volumes' || 'Users'] => true,
    ['media', _] => true,
    _ => _systemFolders.any((folder) => isWithin(path, folder)),
  };
}

/// Whether [path] is in the Library of the Mac home folder [home], which holds
/// settings, passwords and caches and which Finder hides. iCloud Drive and other
/// cloud drives keep the person's own files there.
bool isMacSettingsFolder(String path, String home) =>
    isWithin(path, '$home/Library') &&
    !isWithin(path, '$home/Library/Mobile Documents/com~apple~CloudDocs') &&
    !path.startsWith('$home/Library/CloudStorage/');

/// The kinds of mount that can be a Quark's own network drive: every way a
/// Linux desktop mounts one (#3700), and Finder and rclone on a Mac.
const _networkFileSystems = {
  'fuse.gvfsd-fuse',
  'fuse.rclone',
  'fuse',
  'davfs',
  'webdav',
  'macfuse',
};

/// Where network drives are mounted, read from [mounts], the text of
/// `/proc/self/mounts`.
Set<String> networkMounts(String mounts) => {
  for (final line in mounts.split('\n'))
    if (line.split(' ') case [final source, final path, final type, ...]
        when _networkFileSystems.contains(type) &&
            (type != 'fuse' || source.startsWith('http')) &&
            // A disk of the computer's own, in a format macOS can't read.
            (type != 'macfuse' || !source.startsWith('/dev/')))
      // Spaces and other separators in a mount's path are written as octal.
      path.replaceAllMapped(
        RegExp(r'\\([0-7]{3})'),
        (m) => String.fromCharCode(int.parse(m[1]!, radix: 8)),
      ),
};

/// [name] as one folder name every drive an upload can land on holds, by the
/// Quark's own rules for file names (`storageutil.SafeFileName`), which it
/// does not apply to the folders a file is sent to.
String cleanFolderName(String name) {
  final cleaned = name
      .replaceAll(RegExp(r'[:*?"<>|/\\\x00-\x1f\x7f]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '');
  return cleaned.isEmpty ? 'folder' : cleaned;
}

/// [name], or [name] with the first free `_(n)` after it, so that it is none
/// of [taken]. Names that differ only by case count as the same.
String uniqueFolderName(String name, Iterable<String> taken) {
  final used = {for (final other in taken) other.toLowerCase()};
  var candidate = name;
  for (var n = 1; used.contains(candidate.toLowerCase()); n++) {
    candidate = '${name}_($n)';
  }
  return candidate;
}
