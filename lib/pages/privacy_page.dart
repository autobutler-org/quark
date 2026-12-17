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
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    Scrollable.ensureVisible(
      targetContext,
      duration: (!animate || reducedMotion)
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
                        'Last updated: December 17, 2026',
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
                              title: 'Stored on your Quark device',
                              body:
                                  'Your files, photos, albums, calendar events, '
                                  'feeds, end-to-end encrypted chat ciphertext, and '
                                  'encrypted vault ciphertext live on your own '
                                  'Quark hardware. Passwords are never stored in '
                                  'plain text: the app derives split keys locally '
                                  'using Argon2id and HKDF-SHA256, and your Quark '
                                  'stores only a salted SHA-256 digest of the auth '
                                  'key.',
                            ),
                            PrivacyTopic(
                              title: 'Stored on this device',
                              body:
                                  'Saved Quark addresses, theme choices, and local '
                                  'settings are stored in platform preferences. On '
                                  'mobile and desktop apps, your active session '
                                  'token and unwrapped chat identity seeds stay in '
                                  'the platform secure keystore while signed in and '
                                  'are cleared on sign-out. On the web, chat keys '
                                  'are never written to disk. Vault keys and '
                                  'decrypted entries stay in memory only and lock '
                                  'after 15 minutes idle or at sign-out.',
                            ),
                            PrivacyTopic(
                              title: 'Account deletion and device reset',
                              body:
                                  'Any user can delete their own account under '
                                  'Settings > Account > Account and data > Delete '
                                  'account (files and other household accounts stay '
                                  'intact). An admin can wipe a Quark under Quark '
                                  'admin > Maintenance > Reset this Quark.',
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
                              platforms: 'iOS',
                              purpose:
                                  'Takes a photo directly when you choose the '
                                  'camera inside a file upload picker.',
                              whenUsed:
                                  'Only when you explicitly select the camera to '
                                  'upload a new photo.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.mic,
                              title: 'Microphone / Audio Recording',
                              platforms: 'iOS & Android',
                              purpose:
                                  'Records a voice memo and saves it directly on '
                                  'your Quark.',
                              whenUsed:
                                  'Only while you are actively recording a voice '
                                  'memo from Files > Record.',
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
                                  'backups, delivers scheduled calendar alerts and '
                                  'morning summaries on time, and restores alerts '
                                  'after a phone restart or app update.',
                              whenUsed:
                                  'Only when you enable calendar alerts, morning '
                                  'summaries, feed or backup notifications, or '
                                  'background phone backup.',
                            ),
                            PrivacyPermissionRow(
                              icon: QuarkIcons.cloud_sync_outlined,
                              title: 'Background Sync & Media Playback',
                              platforms: 'iOS & Android',
                              purpose:
                                  'Keeps music playing with lock-screen controls in '
                                  'the background and lets Phone backup upload '
                                  'photos while the app is closed, respecting your '
                                  'Wi-Fi-only and charging-only settings.',
                              whenUsed:
                                  'Only while playing music or when Phone backup is '
                                  'switched on.',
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
                                  'answers, and Vault entries are encrypted on your '
                                  'device with libsodium (XChaCha20-Poly1305) '
                                  'before reaching your Quark. Someone with the '
                                  'disk, a database copy, or a backup sees only '
                                  'ciphertext.\n\n'
                                  'Limits to know: your Quark still sees metadata '
                                  'needed for delivery (channel membership, '
                                  'timestamps, sizes, read markers, typing, and '
                                  'presence). In a browser, the Quark serves the '
                                  'web app code itself — native apps run '
                                  'cryptography independently. Public keys are '
                                  'distributed by your Quark without out-of-band '
                                  'verification yet, and removing a member rotates '
                                  'keys for future messages only. If you lose both '
                                  'your password and recovery phrase, neither an '
                                  'admin nor AutoButler can recover your Vault.',
                            ),
                            PrivacyTopic(
                              title: 'Optional Remote Access',
                              body:
                                  'Remote Access is off by default and must be '
                                  'enabled by a Quark admin. When turned on, your '
                                  'Quark and paired devices enroll in a private '
                                  'encrypted household network coordinated through '
                                  'Autobutler\'s coordination service '
                                  '(quark.ts.autobutler.org). Traffic is '
                                  'end-to-end encrypted directly peer-to-peer '
                                  'when possible, or relayed in encrypted form '
                                  'when firewalls require it. Neither Autobutler '
                                  'nor any relay can read your traffic, and no '
                                  'files are stored on Autobutler servers. '
                                  'Signing out on a phone stops and forgets that '
                                  'device\'s pairing.',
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
                              title:
                                  'Updates, lensfun, feeds, and support links',
                              body:
                                  'OS and Quark updates are managed by NixOS rather '
                                  'than an in-app updater; tapping a version opens '
                                  'GitHub Releases in your browser. Lens correction '
                                  'profiles from lensfun (CC-BY-SA 3.0) are stored '
                                  'and matched locally on your Quark with no '
                                  'runtime network calls. RSS/Atom feeds and '
                                  'followed calendars fetch only URLs you '
                                  'explicitly add. App diagnostic logs stay '
                                  'redacted on your device unless you explicitly '
                                  'save or copy them.',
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
