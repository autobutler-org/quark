import 'package:flutter/foundation.dart';

/// Optional notes an admin may type for the printable household sheet (#5224).
///
/// Nothing here is saved on the Quark or the device; empty values print as
/// blank lines to fill in by hand. There is deliberately no field for any
/// password, recovery phrase, vault data, two-factor secret, one-time code,
/// remote access address, or backup key.
@immutable
class HouseholdSheetFields {
  /// Creates the optional notes for a household sheet.
  const HouseholdSheetFields({
    this.quarkLocation = '',
    this.backupDrivesLocation = '',
    this.backupKeyLocation = '',
    this.recoveryPhraseLocation = '',
    this.internetContractHolder = '',
    this.internetBoxLoginHolder = '',
    this.customDomainHolder = '',
    this.connectionService = '',
  });

  /// Where the Quark sits in the house.
  final String quarkLocation;

  /// Where the backup drives are kept.
  final String backupDrivesLocation;

  /// Where the sealed Backup Key envelope is kept (never the words themselves).
  final String backupKeyLocation;

  /// Where the sealed recovery phrase envelope is kept, and whose it is.
  final String recoveryPhraseLocation;

  /// Whose name the internet contract is in (never a password).
  final String internetContractHolder;

  /// Whose name the internet box login is in (never a password).
  final String internetBoxLoginHolder;

  /// Whose name any custom domain account is in (never a password).
  final String customDomainHolder;

  /// Name or address of the away-from-home connection service, when the
  /// household switched from the default (#5661). Never its key.
  final String connectionService;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HouseholdSheetFields &&
          other.quarkLocation == quarkLocation &&
          other.backupDrivesLocation == backupDrivesLocation &&
          other.backupKeyLocation == backupKeyLocation &&
          other.recoveryPhraseLocation == recoveryPhraseLocation &&
          other.internetContractHolder == internetContractHolder &&
          other.internetBoxLoginHolder == internetBoxLoginHolder &&
          other.customDomainHolder == customDomainHolder &&
          other.connectionService == connectionService;

  @override
  int get hashCode => Object.hash(
    quarkLocation,
    backupDrivesLocation,
    backupKeyLocation,
    recoveryPhraseLocation,
    internetContractHolder,
    internetBoxLoginHolder,
    customDomainHolder,
    connectionService,
  );
}
