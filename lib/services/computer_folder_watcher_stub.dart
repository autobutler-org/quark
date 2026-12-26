import 'package:quark/services/computer_folder_watcher.dart';

/// The web has no folders to watch.
ComputerFolderWatcher computerFolderWatcher() => const _NoWatcher();

class _NoWatcher implements ComputerFolderWatcher {
  const _NoWatcher();

  @override
  Future<void> watch(
    List<String> folders, {
    required void Function(Set<String> paths) onChanged,
    required void Function() onLimit,
  }) async {}

  @override
  Future<void> stop() async {}
}
