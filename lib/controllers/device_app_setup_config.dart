// cspell:ignore opds OPDS KOReader Kobo PocketBook Symfonium Amperfy DSub
import 'package:quark/models/opds_setup_models.dart';
import 'package:quark/services/network_drive_service.dart';
import 'package:quark/services/opds_setup_service.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// What tells one kind of connected app from another in
/// `OpdsSetupController` and `OpdsSetupSection`: the device password scope,
/// where its setup info comes from, the words for its errors and
/// confirmations, and what to show before the setup info has loaded.
///
/// [readingApps] is the OPDS book catalog (#4921); [musicApps] is the
/// OpenSubsonic music library (#5424); [networkDrive] is the files opened as a
/// network drive (#5442), the one kind with a choice of what a password may
/// do ([accessChoices]).
class DeviceAppSetupConfig {
  /// Creates the configuration for one kind of connected app.
  const DeviceAppSetupConfig({
    required this.scope,
    required this.getInfo,
    required this.copy,
    required this.loadAction,
    required this.createAction,
    required this.removeAction,
    required this.removeBody,
    required this.addressCopiedMessage,
    required this.passwordCopiedMessage,
    required this.fallbackAddressPath,
    required this.fallbackGuides,
    required this.fallbackTlsNote,
    this.accessChoices = const [],
  });

  /// Reading apps and e-readers that browse the OPDS book catalog.
  static const DeviceAppSetupConfig readingApps = DeviceAppSetupConfig(
    scope: OpdsSetupService.booksOpdsScope,
    getInfo: OpdsSetupService.getInfo,
    copy: DeviceAppCopy.readingApps,
    loadAction: 'load your reading apps',
    createAction: 'create a reading app password',
    removeAction: 'remove that reading app',
    removeBody:
        "That device won't be able to browse or download books from your "
        'Quark until you add it again.',
    addressCopiedMessage: 'Catalog address copied',
    passwordCopiedMessage: 'Reading app password copied',
    fallbackAddressPath: '/opds',
    fallbackGuides: [
      OpdsGuideItem(
        client: 'KOReader',
        steps:
            'Open the top menu, choose Search, then OPDS catalog, tap +, and '
            'enter Quark as the name along with the catalog address, your '
            'username, and your reading app password. You can type the password '
            'in lowercase without dashes.',
      ),
      OpdsGuideItem(
        client: 'Moon+ Reader',
        steps:
            'Open Net Library, tap Add new catalog, enter the catalog address, '
            'your username, and your reading app password, and turn on Trust '
            'self-signed SSL if you are on home Wi-Fi.',
      ),
      OpdsGuideItem(
        client: 'Kobo',
        steps:
            "Kobo's built-in reader does not support OPDS catalogs on its own. "
            'Install KOReader on your Kobo, then open the top menu, choose '
            'Search, then OPDS catalog, tap +, and enter the catalog address, '
            'your username, and your reading app password.',
      ),
      OpdsGuideItem(
        client: 'PocketBook, iPhone, and iPad apps',
        steps:
            'Open your reading app, add an OPDS catalog or network library, and '
            'enter the catalog address, your username, and your reading app '
            'password. You can type the password in lowercase without dashes.',
      ),
    ],
    fallbackTlsNote:
        "KOReader and Moon+ Reader work with Quark's home certificate right "
        'away. Reading apps on iPhone or iPad and some stock PocketBook readers '
        'need a trusted certificate (such as Remote access or a custom '
        'certificate).',
  );

  /// Music player apps that play the music library over OpenSubsonic.
  static const DeviceAppSetupConfig musicApps = DeviceAppSetupConfig(
    scope: OpdsSetupService.musicSubsonicScope,
    getInfo: OpdsSetupService.getMusicInfo,
    copy: DeviceAppCopy.musicApps,
    loadAction: 'load your music apps',
    createAction: 'create a music app password',
    removeAction: 'remove that music app',
    removeBody:
        "That device won't be able to play music from your Quark until you "
        'add it again.',
    addressCopiedMessage: 'Server address copied',
    passwordCopiedMessage: 'Music app password copied',
    // A Subsonic app takes the server address and adds /rest itself.
    fallbackAddressPath: '',
    fallbackGuides: [
      OpdsGuideItem(
        client: 'Symfonium (Android)',
        steps:
            'Open Manage media providers, tap Add media provider, choose '
            'Subsonic, and enter the server address, your username, and your '
            'music app password. You can paste it with or without dashes.',
      ),
      OpdsGuideItem(
        client: 'Amperfy (iPhone / iPad / Mac)',
        steps:
            'Choose Subsonic on the login screen, enter the server address, '
            'your username, and your music app password, and tap Login.',
      ),
    ],
    fallbackTlsNote:
        "Android apps like Symfonium and DSub can trust Quark's home "
        'certificate in their server settings. Music apps on iPhone or iPad '
        'need a trusted certificate (such as Remote access or a custom '
        'certificate).',
  );

  /// Computers and phones that open the account's files as a network drive.
  /// Its steps are on the mount guide beside the card, so it has no guides of
  /// its own and the card offers no Setup instructions.
  static const DeviceAppSetupConfig networkDrive = DeviceAppSetupConfig(
    scope: NetworkDriveService.readWriteScope,
    accessChoices: [
      DeviceAccessOption(
        id: NetworkDriveService.readWriteScope,
        label: 'Can view and change files',
      ),
      DeviceAccessOption(id: NetworkDriveService.readScope, label: 'View only'),
    ],
    getInfo: NetworkDriveService.getSetupInfo,
    copy: DeviceAppCopy.networkDrive,
    loadAction: 'load your device passwords',
    createAction: 'create a device password',
    removeAction: 'remove that device password',
    removeBody:
        "That device won't be able to open your files as a network drive "
        'until you add it again.',
    addressCopiedMessage: 'Server address copied',
    passwordCopiedMessage: 'Device password copied',
    fallbackAddressPath: '/dav/files/',
    fallbackGuides: [],
    fallbackTlsNote:
        'The steps for your computer or phone are under Connect a computer '
        'or phone, below your device passwords.',
  );

  /// Device password scope, such as `books:opds` or `music:subsonic`. With
  /// [accessChoices] it is the one chosen until the user picks another.
  final String scope;

  /// The scopes a new password may have, each with its plain-words name,
  /// when this kind of app has more than one. The card then lists the
  /// passwords of every one. Empty means [scope] alone.
  final List<DeviceAccessOption> accessChoices;

  /// Every scope this kind of app's passwords may carry.
  List<String> get scopes => accessChoices.isEmpty
      ? [scope]
      : [for (final choice in accessChoices) choice.id];

  /// Fetches the addresses, username, setup guides, and TLS note.
  final Future<OpdsSetupInfo> Function() getInfo;

  /// Titles, labels, and key prefix the package widgets render.
  final DeviceAppCopy copy;

  /// `Errors.message` action for a failed list load.
  final String loadAction;

  /// `Errors.message` action for a failed password creation.
  final String createAction;

  /// `Errors.message` action for a failed removal.
  final String removeAction;

  /// Body of the dialog that confirms removing a device.
  final String removeBody;

  /// Snack bar text after the address is copied.
  final String addressCopiedMessage;

  /// Snack bar text after the one-time password is copied.
  final String passwordCopiedMessage;

  /// Path added to the app's own server address when the setup info did not
  /// load, such as `/opds`.
  final String fallbackAddressPath;

  /// Setup guides shown when the setup info did not load. Empty, with no
  /// guides from the setup info either, hides the card's Setup instructions.
  final List<OpdsGuideItem> fallbackGuides;

  /// TLS compatibility note shown when the setup info did not load.
  final String fallbackTlsNote;
}
