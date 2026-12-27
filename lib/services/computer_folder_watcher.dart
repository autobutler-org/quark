import 'package:quark/services/computer_folder_watcher_stub.dart'
    if (dart.library.io) 'package:quark/services/computer_folder_watcher_io.dart'
    as platform;

/// Tells folder backup which files change on the computer (#5575).
///
/// It watches folders, not files, and never opens either. It can miss a
/// change, so a full scan still runs now and then. A test passes its own.
abstract interface class ComputerFolderWatcher {
  /// The computer this app runs on. Sees nothing on the web.
  factory ComputerFolderWatcher() => platform.computerFolderWatcher();

  /// Watches [folders] and every folder inside them that a backup reads, in
  /// place of any watched before. Completes once they are all watched.
  ///
  /// [onChanged] is called at most once a second with the paths that were
  /// made, changed, renamed or removed; a path may be a folder, which stands
  /// for everything in it. A folder that is missing is watched from when it
  /// appears, and is then reported as changed. [onLimit] is called when the
  /// system allows no more watches. Nothing is watched from then on.
  Future<void> watch(
    List<String> folders, {
    required void Function(Set<String> paths) onChanged,
    required void Function() onLimit,
  });

  /// Stops watching.
  Future<void> stop();
}
