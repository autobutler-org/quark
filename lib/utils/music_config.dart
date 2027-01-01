/// Tuning values for the Music page (#6085), and what it uploads as music.
class MusicConfig {
  const MusicConfig._();

  /// The folder that music uploaded from the Music page goes into: at the top
  /// of a drive for an admin, and in the account's home, `users/<name>`, for
  /// anyone else, who may write nowhere above it (#5130, #6085). Made the
  /// first time music is uploaded there.
  static const String folderName = 'Music';

  /// The audio file extensions the music library indexes, lowercase and
  /// without the dot. Audiobooks (`.m4b`) are excluded here; they belong to
  /// Books (#6085). The file picker offers only these, and uploading music
  /// turns away any other file.
  static const List<String> extensions = [
    'mp3',
    'flac',
    'm4a',
    'aac',
    'ogg',
    'opus',
    'wav',
    'wma',
  ];

  /// Whether [fileName] ends in one of [extensions], in any case.
  static bool isMusic(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return dot >= 0 &&
        extensions.contains(fileName.substring(dot + 1).toLowerCase());
  }
}
