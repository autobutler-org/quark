import 'package:flutter/foundation.dart';

/// The household's shared photo library (#4181) as the signed-in account sees
/// it: one folder on the Quark's built-in storage that everyone in it adds
/// photos to and sees.
@immutable
class SharedLibrary {
  const SharedLibrary({required String this.path, this.groupId})
    : enabled = true;

  /// No library: it is turned off, or this account isn't in it.
  const SharedLibrary.off() : enabled = false, path = null, groupId = null;

  /// Reads the Quark's answer. Throws a [FormatException] for a library that
  /// is on with no [path]: a phone backing up into it must not guess where it
  /// is.
  factory SharedLibrary.fromJson(Map<String, dynamic> json) => switch (json) {
    {'enabled': false} => const SharedLibrary.off(),
    {'enabled': true, 'path': final String path} when path.isNotEmpty =>
      SharedLibrary(path: path, groupId: json['groupId'] as int?),
    _ => throw const FormatException('Unexpected shared library answer'),
  };

  /// Whether this account has a shared library to use.
  final bool enabled;

  /// The library's folder on built-in storage, null when not [enabled].
  final String? path;

  /// The group whose members are in the library, null when not [enabled].
  final int? groupId;

  /// Whether the photo at [relPath] on [serial] is in the library, for
  /// listings whose entries don't say, such as an album's.
  bool contains(String serial, String relPath) =>
      enabled && serial.isEmpty && relPath.startsWith('$path/');

  @override
  bool operator ==(Object other) =>
      other is SharedLibrary &&
      other.enabled == enabled &&
      other.path == path &&
      other.groupId == groupId;

  @override
  int get hashCode => Object.hash(enabled, path, groupId);
}

/// What moving photos into or out of the shared library did: the photos that
/// [moved], by where they were, and the ones [skipped], each with the
/// Quark's reason.
typedef SharedLibraryMove = ({
  List<({String serial, String relPath})> moved,
  List<({String serial, String relPath, String reason})> skipped,
});
