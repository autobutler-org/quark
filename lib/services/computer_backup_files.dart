import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_files_stub.dart'
    if (dart.library.io) 'package:quark/services/computer_backup_files_io.dart'
    as platform;
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/computer_backup_config.dart';

/// A folder most people want backed up, offered as a shortcut into the
/// folder chooser.
enum ComputerFolderShortcut {
  /// Where a browser saves files.
  downloads,

  /// Where most apps save documents.
  documents,
}

/// The computer's files as folder backup reads them (#5574). It only reads:
/// nothing here writes, changes or deletes a file.
///
/// A test passes its own.
abstract interface class ComputerBackupFiles {
  /// The computer this app runs on. Finds nothing on the web.
  factory ComputerBackupFiles() => platform.computerBackupFiles();

  /// What to call this computer before the person says otherwise.
  Future<String> computerName();

  /// Where the system keeps the folders worth a shortcut. One that is not
  /// set up is left out. Neither is opened.
  Future<Map<ComputerFolderShortcut, String>> shortcuts();

  /// Asks the person for a folder, starting in [startIn]. Null when they
  /// cancel.
  Future<String?> chooseFolder({String? startIn});

  /// Where [path] really is, or why it can't be added beside the folders
  /// already [added]. Exactly one of the two is set.
  Future<({String? path, ComputerFolderRefusal? refusal})> checkFolder(
    String path, {
    required List<String> added,
  });

  /// Lists the files in [folders], in a stable order, at most [maxFiles]
  /// altogether, passing over what the rules in `computer_backup_rules.dart`
  /// say. No file is opened.
  ///
  /// With [only], looks at just those paths of each folder, relative to it,
  /// and at everything inside the ones that are folders. A path that is gone
  /// is left out.
  Future<ComputerBackupScan> scan(
    List<String> folders, {
    int maxFiles = ComputerBackupConfig.maxFiles,
    Map<String, Set<String>>? only,
  });

  /// The paths of those of [files] that are certainly no longer there: the
  /// folder that held each one can be read, and does not list it. One on a
  /// drive that is not plugged in, or in a folder that can't be opened, is
  /// not among them.
  Future<Set<String>> gone(List<ComputerFile> files);

  /// The SHA-256 of the file at [path] in lowercase hex, read as a stream.
  /// Throws when it cannot be read.
  Future<String> hash(String path, {required int size});

  /// [file] as it is on the computer now, null when it is gone.
  Future<ComputerFile?> look(ComputerFile file);

  /// The bytes of the file at [path], to send a range at a time. Null when
  /// it cannot be read.
  Future<UploadChunkSource?> open(String path);
}
