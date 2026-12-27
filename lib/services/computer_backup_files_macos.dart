import 'dart:io';

import 'package:quark/models/computer_backup.dart';
import 'package:quark/services/computer_backup_files.dart';
import 'package:quark/services/computer_backup_files_io.dart';
import 'package:quark/services/computer_folder_access.dart';
import 'package:quark/utils/cloud_only_file.dart';
import 'package:quark/utils/computer_backup_config.dart';
import 'package:quark/utils/computer_backup_rules.dart';

/// The Mac app's folders (#5683): the same reading as on Linux, through access
/// the sandbox gives one folder at a time.
class MacComputerBackupFiles extends LocalComputerBackupFiles {
  /// Creates a reader. A test passes its own [home], [mounts] and
  /// [isCloudOnly].
  factory MacComputerBackupFiles({
    String? home,
    Future<String> Function()? mounts,
    bool Function(String path) isCloudOnly = isCloudOnlyFile,
  }) {
    const access = ComputerFolderAccess();
    return MacComputerBackupFiles._(
      home ?? realHome(Platform.environment['HOME'] ?? ''),
      access,
      mounts ?? access.mounts,
      isCloudOnly,
    );
  }

  const MacComputerBackupFiles._(
    this._macHome,
    this._access,
    Future<String> Function() mounts,
    bool Function(String path) isCloudOnly,
  ) : super(home: _macHome, mounts: mounts, isCloudOnly: isCloudOnly);

  final String _macHome;
  final ComputerFolderAccess _access;

  /// The person's home folder. The sandbox tells the app that [home] is a
  /// folder of its own inside it.
  static String realHome(String home) =>
      home.split('/Library/Containers/').first;

  /// Neither folder can be moved, and both are called this on the disk in every
  /// language.
  @override
  Future<Map<ComputerFolderShortcut, String>> shortcuts() async => {
    ComputerFolderShortcut.downloads: '$_macHome/Downloads',
    ComputerFolderShortcut.documents: '$_macHome/Documents',
  };

  @override
  Future<({String? path, ComputerFolderRefusal? refusal})> checkFolder(
    String path, {
    required List<String> added,
  }) async {
    final answer = await super.checkFolder(path, added: added);
    final real = answer.path;
    if (real == null) return answer;
    if (isMacSettingsFolder(real, _macHome)) {
      return (path: null, refusal: ComputerFolderRefusal.hidden);
    }
    // Now, while the person's choice still lets the app read it.
    await _access.keep(real);
    return answer;
  }

  @override
  Future<ComputerBackupScan> scan(
    List<String> folders, {
    int maxFiles = ComputerBackupConfig.maxFiles,
    Map<String, Set<String>>? only,
  }) async {
    await _access.open(folders);
    return super.scan(folders, maxFiles: maxFiles, only: only);
  }
}
