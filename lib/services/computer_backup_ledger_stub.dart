import 'package:quark/services/computer_backup_ledger.dart';

/// The web has no folders to back up, so its record is never read: one in
/// memory keeps the shared code compiling.
Future<ComputerBackupLedger> openComputerBackupLedgerPlatform(
  String accountKey,
) async => ComputerBackupLedger();
