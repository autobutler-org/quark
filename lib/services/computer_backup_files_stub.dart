import 'package:quark/services/computer_backup_files.dart';

/// The web cannot read a computer's folders, and Settings does not offer
/// folder backup there.
ComputerBackupFiles computerBackupFiles() =>
    throw UnsupportedError('Folder backup needs the desktop app');
