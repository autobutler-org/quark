// cspell:ignore opds OPDS KOReader Kobo PocketBook
import 'package:flutter/foundation.dart';

/// One active reading-app device password shown in [OpdsSetupSectionCard].
@immutable
class OpdsDeviceItem {
  /// Creates a display record for a connected reading app or e-reader.
  const OpdsDeviceItem({
    required this.id,
    required this.label,
    required this.prefix,
    required this.createdLabel,
    required this.lastUsedLabel,
  });

  /// Stable identifier used in callbacks and widget keys.
  final String id;

  /// Friendly device name chosen by the user, such as "Kindle Paperwhite".
  final String label;

  /// First four characters of the generated password for identification only.
  final String prefix;

  /// Human-readable creation time, such as "2 days ago".
  final String createdLabel;

  /// Human-readable last-used label, such as "Last used 5m ago" or
  /// "Never used".
  final String lastUsedLabel;
}

/// One copyable OPDS catalog address shown during reading-app setup.
@immutable
class OpdsAddressItem {
  /// Creates a copyable catalog address option.
  const OpdsAddressItem({
    required this.kind,
    required this.label,
    required this.url,
  });

  /// Address category: `"local"`, `"lan"`, or `"remote"`.
  final String kind;

  /// Plain-language label such as `"Home Wi-Fi"` or `"Remote access"`.
  final String label;

  /// Full catalog URL such as `"https://quark.local/opds"`.
  final String url;
}

/// Plain-language setup instructions for one reading app or e-reader.
@immutable
class OpdsGuideItem {
  /// Creates setup instructions for [client].
  const OpdsGuideItem({required this.client, required this.steps});

  /// Client or device name, such as `"KOReader"`, `"Moon+ Reader"`, or
  /// `"Kobo"`.
  final String client;

  /// Plain-language instructions for adding the Quark catalog in [client].
  final String steps;
}

/// Data rendered by [OpdsSetupRevealDialog], either after minting a new
/// one-time reading app password or when viewing setup instructions only.
@immutable
class OpdsCreatedCredential {
  /// Creates setup details for a reading app.
  const OpdsCreatedCredential({
    required this.label,
    required this.username,
    required this.addresses,
    required this.guides,
    required this.tlsNote,
    this.password,
  });

  /// Friendly device label when showing a newly created password, or empty
  /// when showing setup instructions alone.
  final String label;

  /// One-time formatted Crockford Base32 password, or null when viewing
  /// instructions without minting a new credential.
  final String? password;

  /// Account username entered in the reading app.
  final String username;

  /// Copyable catalog addresses (Home Wi-Fi, LAN IP fallback, Remote access).
  final List<OpdsAddressItem> addresses;

  /// Plain-language setup guides (KOReader, Moon+ Reader, Kobo, and others).
  final List<OpdsGuideItem> guides;

  /// Plain-language TLS certificate compatibility note.
  final String tlsNote;
}
