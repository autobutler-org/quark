import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Account tab of Settings (#2350): the [profile] card (#2419),
/// [landingApp] choice (#4120), [pinnedApps] choice (#4662), a prompt to make
/// a new recovery phrase while the account's is short (#3183), a Change password
/// row (#3022), a New recovery phrase row (#5225), sign out,
/// the [sessions] card (#1663), who manages accounts (#2474), with an Account
/// and data row at the bottom that leads to Delete account and, for an admin,
/// Reset this Quark (#2346).
///
/// Account deletion has to be initiated in the app and has to be findable,
/// per App Store Review Guideline 5.1.1(v) (#1762): a tab labeled Account is
/// where a reviewer looks, and a labeled row leading to the flow is the
/// accepted pattern. The row sits below Sign out, set apart from it, and
/// nothing destructive is on this tab itself.
///
/// Accounts and groups are an admin's to manage, so a member is told so
/// rather than left to wonder where account management went, and an admin
/// gets a row to Settings › People where it happens (#2474, #4152).
///
/// Changing the password is for members and admins alike: it is the one
/// change to an account its owner makes without an admin. So is making a new
/// recovery phrase, which every signed-in account can do whatever the length
/// of its old one: the old phrase may be lost, or sealed in an envelope that
/// should stop working (#5225).
///
/// With [onConnectPhone], a Connect a phone row above Change password opens
/// the QR code a phone scans to sign in as this account (#2345). The page
/// passes it only in a browser, which shows the code and never scans one.
///
/// Keys: `new_recovery_phrase_button`, `settings_account_connect_phone`,
/// `settings_account_change_password`, `settings_account_new_recovery_phrase`,
/// `settings_account_users`, `settings_account_admin_note` and
/// `settings_account_and_data`.
class SettingsAccountTab extends StatelessWidget {
  /// Creates the tab.
  const SettingsAccountTab({
    required this.signedIn,
    required this.isAdmin,
    required this.onSignOut,
    required this.onChangePassword,
    required this.onNewRecoveryPhrase,
    required this.onOpenAccountAndData,
    required this.onOpenUsers,
    this.shortRecoveryPhrase = false,
    this.header,
    this.profile,
    this.landingApp,
    this.pinnedApps,
    this.twoFactor,
    this.sessions,
    this.readingApps,
    this.musicApps,
    this.shareLinks,
    this.onConnectPhone,
    super.key,
  });

  /// Whether there is a session to sign out of or an account to delete.
  final bool signedIn;

  /// Whether the Quark says this user is an admin, which adds Reset this
  /// Quark to what the Account and data row names (#1899), and swaps the
  /// note on who manages accounts for a row to Users.
  final bool isAdmin;

  /// Called when the user taps Sign out.
  final VoidCallback onSignOut;

  /// Called when the user taps Change password.
  final VoidCallback onChangePassword;

  /// Called when the user taps Connect a phone; null hides the row.
  final VoidCallback? onConnectPhone;

  /// Whether the account's recovery phrase is shorter than a new one, which
  /// shows a prompt to make a new one until it is (#3183).
  final bool shortRecoveryPhrase;

  /// Called when the user taps New recovery phrase, on that prompt or on the
  /// row every signed-in account has.
  final VoidCallback onNewRecoveryPhrase;

  /// Called when the user taps Account and data.
  final VoidCallback onOpenAccountAndData;

  /// Called when an admin taps Users and groups.
  final VoidCallback onOpenUsers;

  /// Shown above the tab's content and scrolled with it, such as the
  /// page's disconnected banner; null shows nothing.
  final Widget? header;

  /// The Profile card, shown first while signed in; null shows nothing.
  final Widget? profile;

  /// The "Quark opens on" card, shown below [profile] while signed in; null
  /// shows nothing.
  final Widget? landingApp;

  /// The "Pinned apps" card, shown below [landingApp] while signed in; null
  /// shows nothing.
  final Widget? pinnedApps;

  /// The "Two-factor authentication" card, shown above Change password while
  /// signed in (#1341); null shows nothing.
  final Widget? twoFactor;

  /// The Sessions card, shown under Sign out; null shows nothing.
  final Widget? sessions;

  /// The Reading apps & e-readers (OPDS) card, shown beside [sessions] for
  /// accounts with the Books app grant (#4921); null shows nothing.
  final Widget? readingApps;

  /// The Music player apps (OpenSubsonic) card, shown under [readingApps]
  /// (#5424); null shows nothing.
  final Widget? musicApps;

  /// The Share links card, shown under [sessions]; null shows nothing (#1338).
  final Widget? shareLinks;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final sectionGap = SizedBox(height: tokens.spacingMd);
    return ListView(
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        if (header != null) ...[header!, sectionGap],
        if (!signedIn)
          const Text('Not signed in')
        else ...[
          if (profile != null) ...[profile!, sectionGap],
          if (landingApp != null) ...[landingApp!, sectionGap],
          if (pinnedApps != null) ...[pinnedApps!, sectionGap],
          if (shortRecoveryPhrase) ...[
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: EdgeInsets.all(tokens.spacingMd),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(QuarkIcons.key),
                        SizedBox(width: tokens.spacingMd),
                        const Expanded(
                          child: Text(
                            'Your recovery phrase is short; make a new one.',
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: tokens.spacingSm),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Tooltip(
                        message:
                            'Replace your recovery phrase with a longer one',
                        child: FilledButton(
                          key: const ValueKey('new_recovery_phrase_button'),
                          onPressed: onNewRecoveryPhrase,
                          child: const Text('New recovery phrase'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            sectionGap,
          ],
          if (twoFactor != null) ...[twoFactor!, sectionGap],
          if (onConnectPhone != null) ...[
            Tooltip(
              message: 'Show a code your phone scans to sign in',
              child: SettingsRow(
                key: const ValueKey('settings_account_connect_phone'),
                leading: const Icon(QuarkIcons.qr_code),
                title: const Text('Connect a phone'),
                subtitle: const Text(
                  'Scan a code with your phone to sign in there too',
                ),
                chevron: true,
                onTap: onConnectPhone,
              ),
            ),
            const Divider(height: 1),
          ],
          Tooltip(
            message: 'Change the password you sign in with',
            child: SettingsRow(
              key: const ValueKey('settings_account_change_password'),
              leading: const Icon(QuarkIcons.lock_outline),
              title: const Text('Change password'),
              chevron: true,
              onTap: onChangePassword,
            ),
          ),
          const Divider(height: 1),
          Tooltip(
            message: 'Replace your recovery phrase; the old one stops working',
            child: SettingsRow(
              key: const ValueKey('settings_account_new_recovery_phrase'),
              leading: const Icon(QuarkIcons.key),
              title: const Text('New recovery phrase'),
              chevron: true,
              onTap: onNewRecoveryPhrase,
            ),
          ),
          const Divider(height: 1),
          SettingsRow(
            leading: const Icon(QuarkIcons.logout),
            title: const Text('Sign out'),
            onTap: onSignOut,
          ),
          if (sessions != null) ...[sectionGap, sessions!],
          if (readingApps != null) ...[sectionGap, readingApps!],
          if (musicApps != null) ...[sectionGap, musicApps!],
          if (shareLinks != null) ...[sectionGap, shareLinks!],
          sectionGap,
          if (isAdmin)
            SettingsRow(
              key: const ValueKey('settings_account_users'),
              leading: const Icon(QuarkIcons.group_outlined),
              title: const Text('Users and groups'),
              subtitle: const Text(
                'Add accounts, approve requests and manage groups',
              ),
              chevron: true,
              onTap: onOpenUsers,
            )
          else
            const SettingsRow(
              key: ValueKey('settings_account_admin_note'),
              leading: Icon(QuarkIcons.info_outline),
              title: Text('Accounts are managed by an admin'),
              subtitle: Text(
                'An admin of this Quark adds accounts and groups and '
                'decides who else is an admin. Ask one for a new '
                'account or a change to yours.',
              ),
            ),
          // Kept well clear of Sign out, so a mis-tap cannot reach it.
          SizedBox(height: tokens.spacingLg),
          const Divider(height: 1),
          SizedBox(height: tokens.spacingSm),
          SettingsRow(
            key: const ValueKey('settings_account_and_data'),
            leading: const Icon(QuarkIcons.person_outline),
            title: const Text('Account and data'),
            subtitle: Text(
              isAdmin
                  ? 'Delete your account or reset this Quark'
                  : 'Delete your account',
            ),
            chevron: true,
            onTap: onOpenAccountAndData,
          ),
        ],
      ],
    );
  }
}
