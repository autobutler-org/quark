import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/layout/chrome_app_bar.dart';
import 'package:quark/widgets/privacy/privacy_disclosure_section.dart';
import 'package:quark/widgets/privacy/privacy_summary_card.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Sections of [PrivacyPage] that contextual links can jump directly to via
/// `/privacy?section=<slug>`.
enum PrivacySectionAnchor {
  overview('overview', 'Overview'),
  permissions('permissions', 'Permissions'),
  security('security', 'Security'),
  external('external', 'External');

  const PrivacySectionAnchor(this.slug, this.label);

  /// URL query slug (e.g. `permissions`, `security`).
  final String slug;

  /// Short label shown on the section jump chip.
  final String label;

  /// Resolves a `?section=` query parameter, returning null if absent or
  /// unknown.
  static PrivacySectionAnchor? parse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == null || normalized.isEmpty) return null;
    for (final anchor in values) {
      if (anchor.slug == normalized) return anchor;
    }
    return null;
  }
}

/// In-app Privacy Policy, OS permission disclosures, and household security
/// overview (#3988).
///
/// Always reachable at `/privacy` — before connecting a Quark, before
/// accepting terms, while signed out, and from Settings > About > Privacy
/// Policy. Pass [initialSection] (for example `permissions` or `security`) to
/// jump straight to that disclosure section.
class PrivacyPage extends StatefulWidget {
  /// Creates the Privacy Policy page.
  const PrivacyPage({this.initialSection, super.key});

  /// Optional `?section=` query value naming the section to scroll to on open.
  final String? initialSection;

  @override
  State<PrivacyPage> createState() => _PrivacyPageState();
}

class _PrivacyPageState extends State<PrivacyPage> {
  final Map<PrivacySectionAnchor, GlobalKey> _sectionKeys = {
    for (final anchor in PrivacySectionAnchor.values) anchor: GlobalKey(),
  };

  PrivacySectionAnchor? _activeSection;

  @override
  void initState() {
    super.initState();
    _activeSection = PrivacySectionAnchor.parse(widget.initialSection);
    final initial = _activeSection;
    if (initial != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _scrollToSection(initial, animate: false);
      });
    }
  }

  @override
  void didUpdateWidget(covariant PrivacyPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSection != widget.initialSection) {
      final target = PrivacySectionAnchor.parse(widget.initialSection);
      if (target != null) {
        setState(() => _activeSection = target);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _scrollToSection(target, animate: false);
        });
      }
    }
  }

  void _scrollToSection(PrivacySectionAnchor anchor, {required bool animate}) {
    final targetContext = _sectionKeys[anchor]?.currentContext;
    if (targetContext == null) return;
    Scrollable.ensureVisible(
      targetContext,
      duration: (!animate || reduceMotionOf(context))
          ? Duration.zero
          : const Duration(milliseconds: 250),
      curve: Curves.easeOut,
      alignment: 0.0,
    );
  }

  void _onSelectSection(PrivacySectionAnchor anchor) {
    setState(() => _activeSection = anchor);
    _scrollToSection(anchor, animate: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Scaffold(
      appBar: ChromeAppBar(title: const Text('Privacy Policy')),
      body: Column(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: tokens.background,
              border: Border(bottom: BorderSide(color: tokens.border)),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingLg,
                vertical: tokens.spacingSm,
              ),
              child: Row(
                children: [
                  for (final anchor in PrivacySectionAnchor.values) ...[
                    ChoiceChip(
                      mouseCursor: WidgetStateMouseCursor.clickable,
                      key: ValueKey('privacy_jump_${anchor.slug}'),
                      label: Text(anchor.label),
                      selected: _activeSection == anchor,
                      materialTapTargetSize: MaterialTapTargetSize.padded,
                      onSelected: (_) => _onSelectSection(anchor),
                    ),
                    if (anchor != PrivacySectionAnchor.values.last)
                      SizedBox(width: tokens.spacingSm),
                  ],
                ],
              ),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              key: const ValueKey('privacy_scroll'),
              padding: EdgeInsets.fromLTRB(
                tokens.spacingLg,
                tokens.spacingLg,
                tokens.spacingLg,
                tokens.spacingXl + tokens.spacingSm,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Privacy Policy & Disclosures',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: tokens.foreground,
                        ),
                      ),
                      SizedBox(height: tokens.spacingXs),
                      Text(
                        'Last updated: January 1, 2027',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: tokens.mutedForeground,
                        ),
                      ),
                      SizedBox(height: tokens.spacingMd),
                      const PrivacySummaryCard(),
                      SizedBox(height: tokens.spacingLg),
                      KeyedSubtree(
                        key: _sectionKeys[PrivacySectionAnchor.overview],
                        child: PrivacyDisclosureSection(
                          key: const ValueKey('privacy_section_overview'),
                          title: 'Data Practices & Storage',
                          icon: QuarkIcons.home,
                          highlighted:
                              _activeSection == PrivacySectionAnchor.overview,
                          children: const [
                            PrivacyTopic(
                              title:
                                  'Zero telemetry, analytics, or advertising',
                              body:
                                  'Quark includes no analytics SDKs, no tracking '
                                  'pixels, no ad frameworks, and no automatic crash '
                                  'uploads. AutoButler does not receive usage '
                                  'metrics or maintain a cloud copy of your '
                                  'household files, photos, messages, or password '
                                  'vault.',
                            ),
                            PrivacyTopic(
                              title: 'What reaches AutoButler',
                              body:
                                  'Two optional features send AutoButler a few '
                                  'technical details: Remote Access, such as a '
                                  'generated device name and IP addresses, and '
                                  'chat alerts on iPhone and Mac, a push '
                                  'token.\n\n'
                                  'App stores count data as "collected" when it '
                                  'leaves your phone, even when it only goes to '
                                  'your own Quark. That is why a store listing '
                                  'can name photos, files or calendar events.',
                            ),
                            PrivacyTopic(
                              title: 'Stored on your Quark device',
                              body:
                                  'Your files, photos, albums, calendar events, '
                                  'feeds, end-to-end encrypted chat ciphertext, '
                                  'and encrypted vault ciphertext live on your '
                                  'own Quark hardware. Passwords are never '
                                  'stored in plain text: the app derives split '
                                  'keys locally using Argon2id, with a salt for '
                                  'each account, and HKDF-SHA256. Your Quark '
                                  'stores only a SHA-256 digest of the auth '
                                  'key.',
                            ),
                            PrivacyTopic(
                              title: 'Stored on this device',
                              body:
                                  'Saved Quark addresses, theme choices, and '
                                  'local settings are stored in platform '
                                  'preferences. On mobile and desktop apps, '
                                  'your active session token, unwrapped chat '
                                  'identity seeds, and unwrapped vault key stay '
                                  'in the platform secure keystore while you '
                                  'are signed in, and are deleted immediately '
                                  'when you sign out, switch accounts, remove '
                                  'the Quark, or when your session expires. On '
                                  'the web, your chat identity seeds and vault '
                                  'key are kept encrypted in browser storage '
                                  'under a non-extractable browser encryption '
                                  'key for the signed-in session so reloads, '
                                  'new tabs, and browser restarts stay unlocked '
                                  'without extra password prompts, and both the '
                                  'encrypted keys and browser wrapping key are '
                                  'deleted when you sign out or your session '
                                  'expires. If you turn on biometric autofill '
                                  'on iOS or Android, your phone also keeps a '
                                  'copy of the vault key that only your '
                                  'fingerprint or face can open, and an '
                                  'encrypted copy of your vault entries for '
                                  'filling logins in other apps; both are '
                                  'deleted when you turn it off or sign '
                                  'out.\n\n'
                                  'On phones and desktops, the app also keeps '
                                  'the text of the channel messages it opens in '
                                  'one encrypted file, so you can search them. '
                                  'It opens only while chat is unlocked, never '
                                  'leaves the device, and is deleted when you '
                                  'sign out. The web app saves no chat '
                                  'messages.',
                            ),
                            PrivacyTopic(
                              title: 'Account deletion and device reset',
                              body:
                                  'Any user can delete their own account under '
                                  'Settings > Account > Account and data > '
                                  'Delete account. Files, chat messages and '
                                  'calendar events stay on the Quark, and other '
                                  'accounts are not affected. An admin can wipe a '
                                  'Quark under Settings > Updates and '
                                  'maintenance > Reset this Quark.',
                              isLast: true,
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: tokens.spacingMd),
                      KeyedSubtree(
                        key: _sectionKeys[PrivacySectionAnchor.permissions],
                        child: PrivacyDisclosureSection(
                          key: const ValueKey('privacy_section_permissions'),
                          title: 'Operating System Permissions',
                          icon: QuarkIcons.devices,
                          highlighted:
                              _activeSection ==
                              PrivacySectionAnchor.permissions,
                          children: const [
                            PrivacyPermissionRow(
                              icon: QuarkIcons.photo_library,
                              title: 'Photo Library & Media Location',
                              platforms: 'iOS & Android',
                              purpose:
                                  'Reads photos and videos to back them up to your '
                                  'Quark, honors partial photo selections, keeps '
                                  'EXIF GPS coordinates intact during backup, and '
                                  'saves downloaded media back to your library.',
                              whenUsed:
                                  'Only when you enable Phone backup, pick photos '
                                  'to upload, free up backed-up photos, or save '
                                  'downloads to your device.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.camera_alt_outlined,
                              title: 'Camera',
                              platforms:
                                  'iOS, Android, macOS, Windows & web browsers',
                              purpose:
                                  "Shows you to the people in a channel's voice "
                                  'room, and on iOS takes a photo when you choose '
                                  'the camera inside a file upload picker. Your '
                                  'picture in a voice room is end-to-end '
                                  'encrypted and is not recorded.',
                              whenUsed:
                                  'Only while your camera is turned on in a voice '
                                  'room you joined, or when you pick it to upload '
                                  'a new photo. You join every voice room with it '
                                  'off, and on a phone it stops while the app is '
                                  'in the background.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.mic,
                              title: 'Microphone / Audio Recording',
                              platforms: 'iOS, Android, macOS & web browsers',
                              purpose:
                                  'Records a voice memo and saves it directly on '
                                  'your Quark, records a voice message for a '
                                  "chat channel, or lets you talk in a channel's "
                                  'voice room. Voice messages and voice rooms are '
                                  'end-to-end encrypted, and a voice room is not '
                                  'recorded.',
                              whenUsed:
                                  'Only while you are actively recording from '
                                  'Files > Record or in Chat, or while you are in '
                                  'a voice room you joined. While you are muted '
                                  'in a voice room, nothing the microphone hears '
                                  'is sent. A voice room goes on while the phone '
                                  'is locked or another app is open, until you '
                                  'leave it. Nothing is recorded in the '
                                  'background.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.cloud_done_outlined,
                              title: 'Local Network Discovery',
                              platforms: 'iOS & Android',
                              purpose:
                                  'Finds Quark devices advertising _quark._tcp on '
                                  'your home Wi-Fi, connects over LAN or Remote '
                                  'Access, and checks Wi-Fi status for Wi-Fi-only '
                                  'phone backup.',
                              whenUsed:
                                  'When discovering Quarks on your home network and '
                                  'communicating with your saved Quark.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.location_on_outlined,
                              title: 'Location When In Use',
                              platforms: 'iOS',
                              purpose:
                                  'Required by iOS to read location metadata '
                                  'embedded in your photos (EXIF GPS) for backup '
                                  'and the photo map. Quark never tracks your live '
                                  'device location.',
                              whenUsed:
                                  'Only when reading location metadata embedded in '
                                  'your photos.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.notifications_outlined,
                              title: 'Notifications & Exact Alarms',
                              platforms: 'Android',
                              purpose:
                                  'Shows progress during long background phone '
                                  'backups, shows chat alerts whether the app is '
                                  'open or closed (they name the channel, never '
                                  'the message, and pass through no push service), '
                                  'delivers scheduled calendar alerts and '
                                  'morning summaries on time, reminds you when '
                                  'your phone has not backed up in 7 days '
                                  '(scheduled on the phone itself, with no push '
                                  'service), and restores alerts after a phone '
                                  'restart or app update.',
                              whenUsed:
                                  'Only when you enable chat alerts, calendar '
                                  'alerts, morning summaries, feed or backup '
                                  'notifications, or background phone backup.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.notifications_outlined,
                              title: 'Notifications',
                              platforms: 'iOS',
                              purpose:
                                  'Shows chat alerts whether the app is open or '
                                  'closed (they name the channel or person, '
                                  'never the message), calendar alerts, the '
                                  'notices in Quark\'s bell, morning summaries, '
                                  'and a reminder when your phone has not backed '
                                  'up in 7 days. While the app is closed, chat '
                                  'alerts use Apple\'s push service. The others '
                                  'do not.',
                              whenUsed: 'Only after you allow notifications.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.lock_outline,
                              title: 'Biometrics',
                              platforms: 'iOS & Android',
                              purpose:
                                  'Fills passwords from your vault in other '
                                  'apps and browsers with your fingerprint or '
                                  'face. Your phone does the check, and Quark '
                                  'never receives your fingerprint or face data.',
                              whenUsed:
                                  'Only when you turn on biometric autofill '
                                  'for the vault.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.cloud_sync_outlined,
                              title: 'Background Sync & Media Playback',
                              platforms: 'iOS & Android',
                              purpose:
                                  'Keeps music playing, or a book being read '
                                  'aloud in your phone\'s own voice, with '
                                  'lock-screen controls in the background, '
                                  'keeps a voice room you joined going, '
                                  'lets Phone backup upload photos while the app '
                                  'is closed, respecting your Wi-Fi-only and '
                                  'charging-only settings, and, on Android, '
                                  'keeps a connection open to your own Quark so '
                                  'chat alerts arrive right away.',
                              whenUsed:
                                  'Only while playing music, while Read aloud is '
                                  'reading a book, while you are in a voice '
                                  'room, when Phone backup is switched on, or, '
                                  'on Android, when you turn on Instant chat '
                                  'alerts.',
                              isLast: true,
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: tokens.spacingMd),
                      KeyedSubtree(
                        key: _sectionKeys[PrivacySectionAnchor.security],
                        child: PrivacyDisclosureSection(
                          key: const ValueKey('privacy_section_security'),
                          title: 'Household Security Disclosures',
                          icon: QuarkIcons.shield_outlined,
                          highlighted:
                              _activeSection == PrivacySectionAnchor.security,
                          children: const [
                            PrivacyTopic(
                              title: 'What an admin vs. a member can see',
                              body:
                                  'Each household member gets a private home folder '
                                  '(users/<name>) hidden from other members unless '
                                  'shared. Admins can browse all folders on the '
                                  'Quark (including every home folder via All '
                                  'files), manage accounts, groups, and sharing, '
                                  'see private chat channel names and topics in the '
                                  'admin list, and reset the Quark.\n\n'
                                  'Admins cannot open another account\'s Password '
                                  'Vault or decrypt private chat channels and '
                                  'direct messages they are not a member of. In '
                                  'anonymous channels, pseudonyms hide identities '
                                  'from regular members, not from admins or channel '
                                  'managers with manage_members.',
                            ),
                            PrivacyTopic(
                              title: 'End-to-end encrypted Chat & Vault',
                              body:
                                  'Chat messages, attachments, reactions, poll '
                                  'answers, and Vault entries are encrypted on '
                                  'your device with libsodium '
                                  '(XChaCha20-Poly1305) before reaching your '
                                  'Quark. Someone with the disk, a database '
                                  'copy, or a backup sees only ciphertext.\n\n'
                                  'The key to each chat channel is shared '
                                  'between members using X-Wing, which combines '
                                  'X25519 with ML-KEM-768. It is designed so '
                                  'that a copy of the data taken today cannot '
                                  'be opened later by a quantum computer. The '
                                  'signatures that show who shared a key are '
                                  'not quantum-safe.\n\n'
                                  'Limits to know: your Quark still sees '
                                  'metadata needed for delivery (channel '
                                  'membership, timestamps, sizes, read markers, '
                                  'typing, and presence). Custom emoji are not '
                                  'end-to-end encrypted: it can see the picture '
                                  'and name of every emoji your household adds, '
                                  'but not which messages use one. Chat '
                                  'nicknames and labels are not either: it can '
                                  'see them, as it can see usernames. Everyone '
                                  'with chat on it can see a nickname, and '
                                  'everyone in a chat its labels. Neither ever '
                                  'appears in anonymous channels. In a browser, the '
                                  'Quark serves the web app code itself — '
                                  'native apps run cryptography independently. '
                                  'Your Quark hands out members\' public keys. '
                                  'The app warns you if a member\'s keys change, '
                                  'and two members can compare their safety '
                                  'number to confirm the keys were right from '
                                  'the start. Safety numbers do not cover '
                                  'anonymous channels. Removing a member '
                                  'rotates keys for future messages only. If '
                                  'you lose both your password and recovery '
                                  'phrase, neither an admin nor AutoButler can '
                                  'recover your Vault.',
                            ),
                            PrivacyTopic(
                              title: 'Optional Remote Access',
                              body:
                                  'Remote Access is off by default and must be '
                                  'enabled by a Quark admin. When turned on, '
                                  'your Quark and paired devices enroll in a '
                                  'private encrypted household network '
                                  'coordinated through AutoButler\'s '
                                  'coordination service '
                                  '(quark.ts.autobutler.org). That service sees '
                                  'a generated name for each device, basic '
                                  'device details, IP addresses, when each '
                                  'device is online, and pairing requests.\n\n'
                                  'Traffic is end-to-end encrypted and goes '
                                  'directly between your devices when possible. '
                                  'To find that path, and to carry traffic when '
                                  'there isn\'t one, your devices use relay '
                                  'servers run by a third party. Neither '
                                  'AutoButler nor any relay can read your '
                                  'traffic, but the relays do see IP addresses. '
                                  'No files are stored on AutoButler servers. '
                                  'Signing out on a phone stops and forgets '
                                  'that device\'s pairing.',
                            ),
                            PrivacyTopic(
                              title: 'Local certificate pinning',
                              body:
                                  'Native mobile and desktop apps pin the SHA-256 '
                                  'fingerprint of your Quark\'s self-signed local '
                                  'TLS certificate on first connection. If the '
                                  'certificate changes unexpectedly, the app blocks '
                                  'the connection until you explicitly choose '
                                  'Forget certificate.',
                              isLast: true,
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: tokens.spacingMd),
                      KeyedSubtree(
                        key: _sectionKeys[PrivacySectionAnchor.external],
                        child: PrivacyDisclosureSection(
                          key: const ValueKey('privacy_section_external'),
                          title: 'Optional External Requests & Contact',
                          icon: QuarkIcons.link,
                          highlighted:
                              _activeSection == PrivacySectionAnchor.external,
                          children: const [
                            PrivacyTopic(
                              title: 'Chat link previews (native apps only)',
                              body:
                                  'When you paste a link into chat on iOS, Android, '
                                  'or desktop, your sending device makes a plain '
                                  'GET request (no cookies, no credentials, no '
                                  'referrer) to read the page title, Open Graph '
                                  'metadata, and a small thumbnail, then encrypts '
                                  'that card inside your message. You can dismiss '
                                  'it before sending. Recipients, the web app, and '
                                  'your Quark never contact linked sites.',
                            ),
                            PrivacyTopic(
                              title: 'Chat alerts on iPhone and Mac',
                              body:
                                  'Apple requires its push service to wake a '
                                  'closed app. Once you allow notifications in '
                                  'the iPhone app, or in the Mac app from the '
                                  'App Store, your Quark stores a push token '
                                  'that Apple issues for the app on that '
                                  'device. When a '
                                  'chat message arrives, your Quark sends that '
                                  'token to a relay AutoButler runs '
                                  '(quark.push.autobutler.org), which asks '
                                  'Apple to wake the device.\n\n'
                                  'Every push says only "New activity". Neither '
                                  'the relay nor Apple receives the message, '
                                  'the channel, the sender, or your account. '
                                  'The relay can see your home\'s IP address, '
                                  'the token, and the time, and does not log or '
                                  'store the address or the token. It keeps '
                                  'hashed copies in memory, never on disk, to '
                                  'limit how often it is called. Apple can see '
                                  'the token, the time, and that the push is '
                                  'for Quark. Your device then asks your Quark '
                                  'directly which channel or person to '
                                  'name.\n\n'
                                  'Turning on chat\'s Do Not Disturb stops '
                                  'these pushes, and signing out deletes the '
                                  'token from your Quark. Android phones, and '
                                  'the Mac app downloaded outside the App '
                                  'Store, use no push service.',
                            ),
                            PrivacyTopic(
                              title: 'Photo map tiles & offline map packs',
                              body:
                                  'By default, photo maps draw from your Quark\'s '
                                  'own offline map pack with zero external '
                                  'requests. An admin can optionally download a '
                                  'regional map pack by region name (never photo '
                                  'coordinates) from GitHub Releases. Users can '
                                  'also opt in to OpenStreetMap public tiles '
                                  '(unless disallowed by an admin) or a custom tile '
                                  'server.',
                            ),
                            PrivacyTopic(
                              title: 'Looking up lyrics online',
                              body:
                                  'Off by default. If an admin turns on Look '
                                  'up lyrics online, a person can ask for the '
                                  'lyrics of one song that has none. Only '
                                  'then, and only after they check what will '
                                  'be sent, your Quark sends that song\'s '
                                  'title, artist, album, and length to LRCLIB '
                                  '(lrclib.net), a free lyrics database.\n\n'
                                  'LRCLIB can see your home\'s IP address, the '
                                  'time, and those song details. The request '
                                  'carries no account, device ID, file, or '
                                  'file name, and Quark never looks up lyrics '
                                  'by itself. Lyrics are kept with the song '
                                  'only when the person taps Save.',
                            ),
                            PrivacyTopic(
                              title: 'Device updates',
                              body:
                                  'A Quark device looks for updates only when '
                                  'an admin turns on Automatic updates, which '
                                  'are off by default, or taps Check for '
                                  'updates. It then downloads signed update '
                                  'files from AutoButler\'s release server '
                                  '(quark.releases.autobutler.org), which uses '
                                  'an outside content delivery network (CDN).\n\n'
                                  'That network can see your home\'s IP address, '
                                  'the time, and which files were requested, '
                                  'including the type of device you have. The '
                                  'request carries no account, device ID, or '
                                  'file details, and none of your data is '
                                  'stored on the CDN. A Quark that runs in a '
                                  'container does not do this. The web app '
                                  'loads its own files from your Quark, not '
                                  'from a CDN.',
                            ),
                            PrivacyTopic(
                              title: 'Google Drive import',
                              body:
                                  'If you choose to import from Google Drive, '
                                  'you sign in with Google and your Quark '
                                  'downloads your files from Google with '
                                  'read-only access. Your Quark revokes and '
                                  'deletes the Google access token when the '
                                  'import finishes or you cancel it.',
                            ),
                            PrivacyTopic(
                              title: 'Showing photos on a TV',
                              body:
                                  'When you cast photos, your Quark looks for '
                                  'TVs on your home network and the TV you pick '
                                  'loads those photos from your Quark. This '
                                  'stays on your home network, but it is not '
                                  'encrypted, because TVs do not support it. '
                                  'The link opens only the photos being cast '
                                  'and stops working when the cast ends, or '
                                  'after six hours.',
                            ),
                            PrivacyTopic(
                              title: 'Release notes, lensfun, feeds, and logs',
                              body:
                                  'Tapping a version opens GitHub Releases in '
                                  'your browser. Lens correction profiles from '
                                  'lensfun (CC-BY-SA 3.0) are stored and '
                                  'matched locally on your Quark with no '
                                  'runtime network calls. RSS/Atom feeds and '
                                  'followed calendars fetch only URLs you '
                                  'explicitly add. App diagnostic logs stay '
                                  'redacted on your device unless you '
                                  'explicitly save or copy them.',
                            ),
                            PrivacyTopic(
                              title: 'Contact & open source',
                              body:
                                  'Questions about privacy or security: '
                                  'support@autobutler.org\n'
                                  'Inspect the full source code at '
                                  'https://github.com/autobutler-org/quark',
                              isLast: true,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
