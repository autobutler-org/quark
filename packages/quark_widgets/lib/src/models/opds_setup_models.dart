// cspell:ignore opds OPDS KOReader Kobo PocketBook Symfonium Amperfy
import 'package:flutter/widgets.dart';
import 'package:quark_icons/quark_icons.dart';

/// The words, icon, and key prefix that tell one kind of connected app from
/// another in [OpdsSetupSectionCard], [OpdsSetupCreateDialog], and
/// [OpdsSetupRevealDialog].
///
/// The three widgets lay out every kind the same way: [readingApps] is the
/// OPDS book catalog (#4921) and [musicApps] is the OpenSubsonic music library
/// (#5424). Every widget key starts with [keyPrefix], so the two cards can sit
/// on one page without sharing a key.
@immutable
class DeviceAppCopy {
  /// Creates the copy for one kind of connected app.
  const DeviceAppCopy({
    required this.keyPrefix,
    required this.icon,
    required this.title,
    required this.description,
    required this.emptyText,
    required this.addLabel,
    required this.createIntro,
    required this.deviceHint,
    required this.readyTitle,
    required this.setupTitle,
    required this.addressLabel,
    required this.qrSemanticLabel,
    required this.qrNote,
    required this.passwordLabel,
    required this.passwordNote,
  });

  /// Reading apps and e-readers that browse the OPDS book catalog (#4921).
  static const DeviceAppCopy readingApps = DeviceAppCopy(
    keyPrefix: 'opds_setup',
    icon: QuarkIcons.menu_book_outlined,
    title: 'Reading apps & e-readers',
    description:
        'Browse and download your books from KOReader, '
        'Moon+ Reader, Kobo, and other reading apps that '
        'support OPDS catalogs.',
    emptyText:
        'No reading apps connected yet. Add a device to get a catalog '
        'address and a password just for your books.',
    addLabel: 'Add reading app',
    createIntro:
        'Name the device and enter your current Quark password to '
        'create a password that only opens your books.',
    deviceHint: 'Kindle Paperwhite, Kobo Clara, iPad',
    readyTitle: 'Reading app ready',
    setupTitle: 'Reading app setup',
    addressLabel: 'Catalog address',
    qrSemanticLabel: 'OPDS catalog address QR code',
    qrNote:
        'Scans the catalog address only — never includes your '
        'password.',
    passwordLabel: 'Reading app password',
    passwordNote:
        'Type this in lowercase without dashes if you like — both '
        'work. Shown once; you can remove this device anytime. It '
        'only opens your books, never your files, photos, chat, or '
        'vault.',
  );

  /// Music player apps that play the music library over OpenSubsonic (#5424).
  static const DeviceAppCopy musicApps = DeviceAppCopy(
    keyPrefix: 'music_apps',
    icon: QuarkIcons.headphones,
    title: 'Music player apps',
    description:
        'Play your music in Symfonium, Amperfy, and other music apps '
        'that can connect to a Subsonic server.',
    emptyText:
        'No music apps connected yet. Add one to get a server address '
        'and a password just for your music.',
    addLabel: 'Add music app',
    createIntro:
        'Name the device and enter your current Quark password to '
        'create a password that only opens your music.',
    deviceHint: 'My phone, iPad, Living room tablet',
    readyTitle: 'Music app ready',
    setupTitle: 'Music app setup',
    addressLabel: 'Server address',
    qrSemanticLabel: 'Music server address QR code',
    qrNote:
        'Scans the server address only — never includes your '
        'password.',
    passwordLabel: 'Music app password',
    passwordNote:
        'You can paste this with or without dashes. Shown once; you can '
        'remove this device anytime. It only opens your music, never '
        'your files, photos, chat, or vault.',
  );

  /// Start of every widget key, such as `opds_setup` or `music_apps`.
  final String keyPrefix;

  /// Icon beside the card title.
  final IconData icon;

  /// Card title.
  final String title;

  /// One or two sentences under the card title saying what connects.
  final String description;

  /// Shown in the card when no device is connected.
  final String emptyText;

  /// Label of the card's add button and title of the create dialog.
  final String addLabel;

  /// Create dialog sentence explaining what the new password opens.
  final String createIntro;

  /// Example device names hinted in the create dialog's name field.
  final String deviceHint;

  /// Reveal dialog title when it shows a new one-time password.
  final String readyTitle;

  /// Reveal dialog title when it shows setup instructions only.
  final String setupTitle;

  /// Label above the copyable address.
  final String addressLabel;

  /// Screen-reader label of the address QR code.
  final String qrSemanticLabel;

  /// Note under the QR code saying it carries the address only.
  final String qrNote;

  /// Label above the one-time password.
  final String passwordLabel;

  /// Note under the one-time password: how to type it and what it opens.
  final String passwordNote;
}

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
