// cspell:ignore DAVx5 davs

import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Platform tabs shown in [WebdavMountGuideCard].
enum WebdavMountPlatform {
  /// macOS Finder.
  mac('Mac'),

  /// Android file apps such as Material Files or DAVx5.
  android('Android'),

  /// Linux desktop file managers (GNOME Files and KDE Dolphin).
  linux('Linux'),

  /// Windows File Explorer.
  windows('Windows');

  const WebdavMountPlatform(this.label);

  /// Plain-words tab label shown to the user.
  final String label;
}

/// An attached removable drive address shown beside the internal drive in
/// [WebdavMountGuideCard].
class WebdavDriveAddress {
  /// Creates a drive entry with a human-readable [name] and VFS [serial].
  const WebdavDriveAddress({required this.name, required this.serial});

  /// Display name for the drive (for example "Backup Drive").
  final String name;

  /// Storage serial used in `/dav/drives/<serial>/`.
  final String serial;
}

/// One server the guide can show addresses for in [WebdavMountGuideCard],
/// such as the Quark on home Wi-Fi or through remote access.
class WebdavServerAddress {
  /// Creates a server entry with a plain-words [label] and its [origin].
  const WebdavServerAddress({required this.label, required this.origin});

  /// Name of the network, such as "Home Wi-Fi" or "Remote access".
  final String label;

  /// The `https://` server address with no path.
  final String origin;
}

/// Plain-words guide for mounting Quark as a network drive from Mac, Android,
/// Linux, and Windows (`docs/design/webdav.md`, #3700).
///
/// Renders copyable server addresses (all accessible folders, the account's
/// personal folder, and any attached USB drives), step-by-step instructions in
/// everyday language, and guidance for large uploads and lost devices.
///
/// Key prefixes: `webdav_mount_guide_card`, `webdav_address_all_files`,
/// `webdav_copy_all_files`, `webdav_address_home`, `webdav_copy_home`,
/// `webdav_address_drive_<serial>`, `webdav_copy_drive_<serial>`,
/// `webdav_username`, `webdav_copy_username`, `webdav_platform_<name>`,
/// `webdav_steps_list`, and `webdav_server_<index>` on each choice of
/// [addresses].
class WebdavMountGuideCard extends StatefulWidget {
  /// Creates the mount guide card.
  const WebdavMountGuideCard({
    required this.serverOrigin,
    this.addresses = const [],
    this.username = '',
    this.drives = const [],
    this.windowsCertificateSupported = false,
    this.initialPlatform = WebdavMountPlatform.mac,
    this.onCopy,
    this.copyUnavailableReason,
    super.key,
  });

  /// Quark's HTTPS origin, such as `https://quark.local`. With two or more
  /// [addresses] it is the one shown until the user picks another.
  final String serverOrigin;

  /// Every server the Quark is reached at (home Wi-Fi, an IP address at
  /// home, remote access). Two or more show a choice above the addresses,
  /// and every address and step follows the one picked (#5442).
  final List<WebdavServerAddress> addresses;

  /// The signed-in user's Quark username, used for the personal folder shortcut
  /// and displayed as the sign-in name.
  final String username;

  /// Optional attached USB drives exposed at `/dav/drives/<serial>/`.
  final List<WebdavDriveAddress> drives;

  /// Whether one-time Windows certificate trust setup is available on this
  /// Quark (Ticket 9 in `docs/design/webdav.md`).
  final bool windowsCertificateSupported;

  /// Platform selected when the card first renders.
  final WebdavMountPlatform initialPlatform;

  /// Copies an address or username. Defaults to [copyToClipboard] when null.
  final Future<void> Function(String text)? onCopy;

  /// Why copying is unavailable right now. Defaults to
  /// [clipboardUnavailableReason] when [onCopy] is null.
  final String? copyUnavailableReason;

  /// Normalizes [origin] by stripping trailing slashes.
  static String normalizeOrigin(String origin) {
    var trimmed = origin.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  /// Returns the address for all accessible folders on the internal drive.
  static String allFilesAddress(String origin) =>
      '${normalizeOrigin(origin)}/dav/files/';

  /// Returns the address for a user's personal home folder.
  static String homeAddress(String origin, String username) =>
      '${normalizeOrigin(origin)}/dav/files/users/'
      '${Uri.encodeComponent(username.trim())}/';

  /// Returns the address for an attached USB drive.
  static String driveAddress(String origin, String serial) =>
      '${normalizeOrigin(origin)}/dav/drives/'
      '${Uri.encodeComponent(serial.trim())}/';

  /// Returns the `davs://` address used by GNOME Files and KDE Dolphin.
  static String linuxAddress(String origin) {
    final addr = allFilesAddress(origin);
    if (addr.startsWith('https://')) {
      return 'davs://${addr.substring('https://'.length)}';
    }
    return addr;
  }

  @override
  State<WebdavMountGuideCard> createState() => _WebdavMountGuideCardState();
}

class _WebdavMountGuideCardState extends State<WebdavMountGuideCard> {
  late WebdavMountPlatform _platform = widget.initialPlatform;
  String? _pickedOrigin;

  /// The picked server while [WebdavMountGuideCard.addresses] still lists
  /// it, else the card's own.
  String get _origin {
    final picked = _pickedOrigin;
    return picked != null && widget.addresses.any((a) => a.origin == picked)
        ? picked
        : widget.serverOrigin;
  }

  Future<void> _copy(String text) {
    final handler = widget.onCopy;
    if (handler != null) {
      return handler(text);
    }
    return copyToClipboard(context, text);
  }

  String? get _copyUnavailableReason => widget.onCopy == null
      ? (widget.copyUnavailableReason ?? clipboardUnavailableReason)
      : widget.copyUnavailableReason;

  List<String> _stepsFor(WebdavMountPlatform platform) {
    switch (platform) {
      case WebdavMountPlatform.mac:
        return const [
          'Make sure your Mac is on the home Wi-Fi.',
          'Open Finder, click Go in the top menu bar, and choose Connect to '
              'Server… (or press ⌘K).',
          'Paste the Server address above and click Connect.',
          'The first time you connect, click Continue when your Mac asks '
              'whether to trust your Quark’s certificate.',
          'Choose Registered User, enter your Quark username and your '
              'one-time device password, check Remember this password in my '
              'keychain, and click Connect.',
          'Your Quark files appear in Finder just like a USB drive.',
        ];
      case WebdavMountPlatform.android:
        return const [
          'Install a free file app such as Material Files (or DAVx5 if you '
              'want Quark inside every app’s file picker).',
          'Connect your phone to the home Wi-Fi and open Material Files.',
          'Open the left menu, tap Add storage, and choose WebDAV server '
              '(making sure HTTPS is selected).',
          'Paste your Quark’s Server address, enter your Quark username and '
              'your one-time device password, and tap Save.',
          'When prompted to trust your Quark’s certificate the first time, '
              'tap Trust.',
          'Tap the new entry in the menu to browse, open, and save your '
              'Quark files.',
        ];
      case WebdavMountPlatform.linux:
        final davsAddr = WebdavMountGuideCard.linuxAddress(_origin);
        return [
          'Open Files (GNOME) and click Other Locations, or click the '
              'location bar in Dolphin (KDE).',
          'Click your Quark if it appears under Networks, or paste $davsAddr.',
          'Accept your Quark’s certificate on the first prompt.',
          'Enter your Quark username and your one-time device password, and '
              'choose Remember forever.',
        ];
      case WebdavMountPlatform.windows:
        final certStep = widget.windowsCertificateSupported
            ? 'Run the one-time Trust this Quark on Windows step first so '
                  'Windows trusts your Quark’s certificate.'
            : 'Trust your Quark’s certificate on this PC first (Windows File '
                  'Explorer does not prompt for self-signed certificates).';
        return [
          certStep,
          'Open File Explorer, select This PC, and click Map network drive.',
          'Pick a drive letter (such as Q:), paste the Server address above, '
              'check Connect using different credentials, and click Finish.',
          'Enter your Quark username and your one-time device password, check '
              'Remember my credentials, and confirm.',
          'Note: Windows limits network-drive downloads to 50 MB by default. '
              'For larger files, use the Quark app.',
        ];
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final captionStyle = TextStyle(
      color: tokens.secondaryForeground,
      fontSize: 13,
    );
    final origin = _origin;
    final allFiles = WebdavMountGuideCard.allFilesAddress(origin);
    final username = widget.username.trim();
    final steps = _stepsFor(_platform);

    return Card(
      key: const ValueKey('webdav_mount_guide_card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          spacing: tokens.spacingMd,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacingXs,
              children: [
                Text(
                  'Connect a computer or phone',
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  'Open your Quark files right from your device with the same '
                  'folders, sharing, and Trash. Sign in with a one-time device '
                  'password rather than your main Quark password.',
                  style: captionStyle,
                ),
              ],
            ),
            if (widget.addresses.length > 1)
              Wrap(
                spacing: tokens.spacingXs,
                runSpacing: tokens.spacingXs,
                children: [
                  for (final (index, address) in widget.addresses.indexed)
                    ChoiceChip(
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      key: ValueKey('webdav_server_$index'),
                      label: Text(address.label),
                      selected: address.origin == origin,
                      onSelected: (_) =>
                          setState(() => _pickedOrigin = address.origin),
                    ),
                ],
              ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: tokens.spacingSm,
              children: [
                _WebdavDetailRow(
                  key: const ValueKey('webdav_address_all_files'),
                  label: 'Server address (all accessible folders)',
                  value: allFiles,
                  copyKey: const ValueKey('webdav_copy_all_files'),
                  onCopy: _copy,
                  copyUnavailableReason: _copyUnavailableReason,
                ),
                if (username.isNotEmpty) ...[
                  _WebdavDetailRow(
                    key: const ValueKey('webdav_address_home'),
                    label: 'Personal folder only',
                    value: WebdavMountGuideCard.homeAddress(origin, username),
                    copyKey: const ValueKey('webdav_copy_home'),
                    onCopy: _copy,
                    copyUnavailableReason: _copyUnavailableReason,
                  ),
                  _WebdavDetailRow(
                    key: const ValueKey('webdav_username'),
                    label: 'Username',
                    value: username,
                    copyKey: const ValueKey('webdav_copy_username'),
                    onCopy: _copy,
                    copyUnavailableReason: _copyUnavailableReason,
                  ),
                ],
                for (final drive in widget.drives)
                  _WebdavDetailRow(
                    key: ValueKey('webdav_address_drive_${drive.serial}'),
                    label: '${drive.name} (USB drive)',
                    value: WebdavMountGuideCard.driveAddress(
                      origin,
                      drive.serial,
                    ),
                    copyKey: ValueKey('webdav_copy_drive_${drive.serial}'),
                    onCopy: _copy,
                    copyUnavailableReason: _copyUnavailableReason,
                  ),
              ],
            ),
            Wrap(
              spacing: tokens.spacingXs,
              runSpacing: tokens.spacingXs,
              children: [
                for (final platform in WebdavMountPlatform.values)
                  ChoiceChip(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    key: ValueKey('webdav_platform_${platform.name}'),
                    label: Text(platform.label),
                    selected: _platform == platform,
                    onSelected: (_) => setState(() => _platform = platform),
                  ),
              ],
            ),
            Column(
              key: const ValueKey('webdav_steps_list'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: tokens.spacingSm,
              children: [
                for (var i = 0; i < steps.length; i++)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: tokens.spacingSm,
                    children: [
                      Text(
                        '${i + 1}.',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          steps[i],
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacingXs,
              children: [
                Text(
                  'For multi-gigabyte uploads over slow or unstable Wi-Fi, '
                  'upload through the Quark app so interrupted transfers can '
                  'resume where they left off.',
                  style: captionStyle,
                ),
                Text(
                  'If a computer or phone is lost or sold, revoke its device '
                  'password in Settings. That device loses access right away '
                  'while your other devices keep working.',
                  style: captionStyle,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _WebdavDetailRow extends StatelessWidget {
  const _WebdavDetailRow({
    required this.label,
    required this.value,
    required this.copyKey,
    required this.onCopy,
    this.copyUnavailableReason,
    super.key,
  });

  final String label;
  final String value;
  final Key copyKey;
  final Future<void> Function(String text) onCopy;
  final String? copyUnavailableReason;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: tokens.secondaryForeground,
            ),
          ),
          Row(
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: SelectableText(
                      value,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ),
              ),
              CopyButton(
                key: copyKey,
                text: value,
                onCopy: onCopy,
                unavailableReason: copyUnavailableReason,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
