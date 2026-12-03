import 'package:quark/services/phone_backup_ledger.dart';

/// The web has no phone library to back up, so its ledger is never read:
/// an in-memory one keeps the shared code compiling.
Future<PhoneBackupLedger> openPhoneBackupLedgerPlatform(
  String accountKey,
) async => InMemoryPhoneBackupLedger();
