// cspell:ignore opds OPDS KOReader Kobo PocketBook Symfonium Amperfy
import 'package:flutter/widgets.dart';
import 'package:quark_icons/quark_icons.dart';

/// The words, icon, and key prefix that tell one kind of connected app from
/// another in [OpdsSetupSectionCard], [OpdsSetupCreateDialog], and
/// [OpdsSetupRevealDialog].
///
/// The three widgets lay out every kind the same way: [readingApps] is the
/// OPDS book catalog (#4921), [musicApps] is the OpenSubsonic music library
/// (#5424), and [networkDrive] is the files opened as a network drive (#5442).
/// Every widget key starts with [keyPrefix], so the cards can sit on one page
/// without sharing a key.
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
    description: 'KOReader, Moon+ Reader, Kobo, and OPDS apps.',
    emptyText: 'No reading apps connected yet.',
    addLabel: 'Add reading app',
    createIntro: 'Creates a device password that only opens your books.',
    deviceHint: 'Kindle Paperwhite, Kobo Clara, iPad',
    readyTitle: 'Reading app ready',
    setupTitle: 'Reading app setup',
    addressLabel: 'Catalog address',
    qrSemanticLabel: 'OPDS catalog address QR code',
    qrNote: 'Address only — no password.',
    passwordLabel: 'Reading app password',
    passwordNote: 'Shown once (dashes optional). Only opens your books.',
  );

  /// Music player apps that play the music library over OpenSubsonic (#5424).
  static const DeviceAppCopy musicApps = DeviceAppCopy(
    keyPrefix: 'music_apps',
    icon: QuarkIcons.headphones,
    title: 'Music player apps',
    description: 'Symfonium, Amperfy, and Subsonic apps.',
    emptyText: 'No music apps connected yet.',
    addLabel: 'Add music app',
    createIntro: 'Creates a device password that only opens your music.',
    deviceHint: 'My phone, iPad, Living room tablet',
    readyTitle: 'Music app ready',
    setupTitle: 'Music app setup',
    addressLabel: 'Server address',
    qrSemanticLabel: 'Music server address QR code',
    qrNote: 'Address only — no password.',
    passwordLabel: 'Music app password',
    passwordNote: 'Shown once (dashes optional). Only opens your music.',
  );

  /// Computers and phones that open the account's files as a network drive
  /// (#5442).
  static const DeviceAppCopy networkDrive = DeviceAppCopy(
    keyPrefix: 'network_drive',
    icon: QuarkIcons.devices,
    title: 'Device passwords',
    description:
        'Each computer or phone that opens your files as a network drive '
        'signs in with a password of its own, never your Quark password.',
    emptyText:
        'No device passwords yet. Add one for the computer or phone you '
        'want to connect.',
    addLabel: 'Add device password',
    createIntro:
        'Name the device, choose what it may do, and enter your current '
        'Quark password to create a password just for that device.',
    deviceHint: 'Living room Mac, Work laptop, My phone',
    readyTitle: 'Device password ready',
    setupTitle: 'Network drive addresses',
    addressLabel: 'Server address',
    qrSemanticLabel: 'Network drive server address QR code',
    qrNote:
        'Scans the server address only — never includes your '
        'password.',
    passwordLabel: 'Device password',
    passwordNote:
        'You can paste this with or without dashes. Shown once; you can '
        'remove this device anytime. It only opens your files as a network '
        'drive, never your chat or vault.',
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

/// One thing a new device password may be allowed to do, offered in
/// [OpdsSetupCreateDialog] when a kind of connected app has more than one,
/// such as a network drive that can change files or only view them (#5442).
@immutable
class DeviceAccessOption {
  /// Creates a choice identified by [id] and shown as [label].
  const DeviceAccessOption({required this.id, required this.label});

  /// Stable identifier used in callbacks and widget keys, such as
  /// `dav:read`.
  final String id;

  /// Plain-words name, such as "View only".
  final String label;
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
    this.accessLabel,
  });

  /// What this password may do, such as "View only", shown first in the
  /// row's details; null when its kind of app has only one level of access.
  final String? accessLabel;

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
