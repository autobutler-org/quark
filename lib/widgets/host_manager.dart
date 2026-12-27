import 'package:material_ui/material_ui.dart';
import 'package:quark/models/pairing_link.dart';
import 'package:quark/models/server_identity.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/identity_service.dart';
import 'package:quark/services/local_trust.dart';
import 'package:quark/utils/clipboard_utils.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/utils/quark_widget.dart';
import 'package:quark/widgets/host_dialog.dart';
import 'package:quark/widgets/hosts/change_host_address_dialog.dart';
import 'package:quark/widgets/hosts/review_quark_id_dialog.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The list of configured Quarks, with switch / add / edit / remove, and
/// Forget certificate for one whose certificate is pinned (#2721), and
/// Support info for one whose support ID is cached on the device (#4543).
///
/// A Quark that presented a certificate other than its pin says so under its
/// address, since the app refuses to connect to it until the pin is
/// forgotten. Forget asks first, and the certificate the Quark presents next
/// is pinned only once the user has compared its fingerprint, beside the old
/// one, and trusted it (#3182).
///
/// Keys: `host_row_<index>`, `host_menu_<index>`, `host_quark_id_<index>`,
/// `host_action_edit_<index>`, `host_action_change_address_<index>`,
/// `host_action_forget_identity_<index>`, `host_action_review_identity_<index>`,
/// `host_action_remove_<index>`, `host_action_forget_certificate_<index>`,
/// `host_action_review_certificate_<index>`,
/// `host_action_support_info_<index>` (keys of `SupportInfoDialog` inside),
/// `host_identity_changed_<index>`, `host_identity_unconfirmed_<index>`,
/// `host_certificate_changed_<index>` (the mismatch notice),
/// `host_certificate_unconfirmed_<index>` (the waiting-certificate notice),
/// and the dialog buttons `forget_identity_cancel`, `forget_identity_confirm`,
/// `review_identity_cancel`, `review_identity_confirm`,
/// `forget_certificate_cancel`, `forget_certificate_confirm`,
/// `review_certificate_cancel` and `review_certificate_trust`.
///
/// Shared by Settings and the login page so a user pointed at a Quark they
/// can't reach can still change hosts without getting past the auth gate
/// (#1639).
///
/// Mount this inline, never inside a dialog or a sheet. Saving a host changes
/// the active host, which re-runs the router's terms gate and can replace the
/// page underneath it (#1623); a route sitting above that page would be torn
/// down mid-transition.
class HostManager extends StatefulWidget {
  const HostManager({super.key, this.onChanged});

  /// Fired after a host is added, edited, removed, or made active, so the
  /// hosting page can reload anything derived from the active host.
  final VoidCallback? onChanged;

  @override
  State<HostManager> createState() => _HostManagerState();
}

class _HostManagerState extends State<HostManager> {
  @override
  void initState() {
    super.initState();
    AppSettings.instance.activeHostNotifier.addListener(_onActiveHostChanged);
    AppSettings.instance.certificatesChanged.addListener(_onActiveHostChanged);
    AppSettings.instance.identitiesChanged.addListener(_onActiveHostChanged);
  }

  @override
  void dispose() {
    AppSettings.instance.activeHostNotifier.removeListener(
      _onActiveHostChanged,
    );
    AppSettings.instance.certificatesChanged.removeListener(
      _onActiveHostChanged,
    );
    AppSettings.instance.identitiesChanged.removeListener(_onActiveHostChanged);
    super.dispose();
  }

  /// Picks up host changes made elsewhere (Settings and the login page can
  /// both be alive across a navigation), and a certificate pinned, refused or
  /// forgotten.
  void _onActiveHostChanged() {
    if (mounted) setState(() {});
  }

  /// Rebuilds and tells the host page, but only while still mounted — a
  /// mutation can have replaced the page via the terms gate.
  void _published() {
    if (!mounted) return;
    setState(() {});
    widget.onChanged?.call();
  }

  Future<void> _setActive(int index) async {
    await AppSettings.instance.setActiveIndex(index);
    _published();
  }

  Future<void> _addOrEdit({int? index}) async {
    final isEdit = index != null;
    final initial = isEdit ? AppSettings.instance.hosts[index] : null;

    final entry = await QuarkWidget.showDialog<HostEntry>(
      context,
      builder: (context) => HostDialog(isEdit: isEdit, initial: initial),
    );
    if (entry == null) return;

    // Saved only once the dialog is gone. Adding a host, or pointing one at a
    // new address, changes the active host — that re-runs the router's terms
    // gate and can replace this page (#1623). Doing it from inside the
    // dialog's own button tore the settings subtree down while the dialog was
    // still on screen, which is what produced the disposed-controller and
    // inherited-element errors.
    if (isEdit) {
      await AppSettings.instance.updateHost(index, entry);
    } else if (entry.identityPublicKey != null && entry.quarkId != null) {
      await IdentityService.savePairedQuarkHost(
        PairingLink(address: entry.hostAddress, quarkId: entry.quarkId!),
        ServerIdentity(
          name: entry.name,
          publicKey: entry.identityPublicKey!,
          quarkId: entry.quarkId!,
        ),
        customName: entry.name,
      );
    } else {
      await AppSettings.instance.addHost(entry);
    }

    _published();
  }

  /// The actions on the Quark at [index], for its menu.
  List<QuarkMenuEntry> _hostMenu(int index) {
    final settings = AppSettings.instance;
    final address = _address(index);
    final hasIdentity = _hasIdentity(index);
    final hasForgottenIdentity = settings.forgottenIdentityFor(address) != null;
    final hasPendingIdentity = settings.pendingIdentityFor(address) != null;
    return [
      QuarkMenuEntry(
        key: ValueKey('host_action_edit_$index'),
        label: 'Edit',
        onSelected: () => _addOrEdit(index: index),
      ),
      if (hasIdentity || hasForgottenIdentity)
        QuarkMenuEntry(
          key: ValueKey('host_action_change_address_$index'),
          label: 'Change address',
          onSelected: () => _changeAddress(index),
        ),
      // Only a Quark with a pinned ID, or one refused for not matching it, has
      // an ID to forget (#4873).
      if (hasIdentity)
        QuarkMenuEntry(
          key: ValueKey('host_action_forget_identity_$index'),
          label: 'Forget Quark ID',
          onSelected: () => _forgetIdentity(index),
        ),
      if (hasPendingIdentity || hasForgottenIdentity)
        QuarkMenuEntry(
          key: ValueKey('host_action_review_identity_$index'),
          label: 'Review Quark ID',
          onSelected: () => _reviewIdentity(index),
        ),
      // Only a Quark with a pin, or one refused for not matching it, has
      // anything to forget.
      if (_hasCertificate(index))
        QuarkMenuEntry(
          key: ValueKey('host_action_forget_certificate_$index'),
          label: 'Forget certificate',
          onSelected: () => _forgetCertificate(index),
        ),
      if (settings.pendingCertificateFor(address) != null)
        QuarkMenuEntry(
          key: ValueKey('host_action_review_certificate_$index'),
          label: 'Review certificate',
          onSelected: () => _reviewCertificate(index),
        ),
      // Read from the device, so it opens with the Quark unreachable.
      if (settings.hosts[index].hasSupportInfo)
        QuarkMenuEntry(
          key: ValueKey('host_action_support_info_$index'),
          label: 'Support info',
          onSelected: () => _showSupportInfo(index),
        ),
      QuarkMenuEntry(
        key: ValueKey('host_action_remove_$index'),
        label: 'Remove',
        destructive: true,
        onSelected: () => _remove(index),
      ),
    ];
  }

  /// Shows what this device cached about the Quark at [index] for support.
  Future<void> _showSupportInfo(int index) {
    final host = AppSettings.instance.hosts[index];
    return QuarkWidget.showDialog<void>(
      context,
      builder: (context) => SupportInfoDialog(
        name: host.name,
        address: host.hostAddress,
        remoteAddress: host.remoteAddress,
        household: host.household,
        nodeName: host.nodeName,
        onCopy: (text) => copyToClipboard(context, text),
        copyUnavailableReason: clipboardUnavailableReason,
        onClose: () => Navigator.of(context).pop(),
      ),
    );
  }

  String _address(int index) => AppSettings.instance.hosts[index].hostAddress;

  bool _hasIdentity(int index) {
    final address = _address(index);
    return AppSettings.instance.hasIdentityFor(address) ||
        AppSettings.instance.identityChangedFor(address);
  }

  bool _hasCertificate(int index) {
    final address = _address(index);
    return AppSettings.instance.hasCertificateFor(address) ||
        AppSettings.instance.certificateChangedFor(address);
  }

  Future<void> _changeAddress(int index) async {
    final host = AppSettings.instance.hosts[index];
    final previousId =
        host.quarkId ??
        AppSettings.instance.forgottenQuarkIdFor(host.hostAddress);
    final result = await QuarkWidget.showDialog<ChangeHostAddressResult>(
      context,
      builder: (context) =>
          ChangeHostAddressDialog(initial: host, previousQuarkId: previousId),
    );
    if (result == null) return;
    await AppSettings.instance.changeHostAddress(
      index,
      hostAddress: result.hostAddress,
      identityPublicKey: result.identityPublicKey,
    );
    _published();
  }

  Future<void> _forgetIdentity(int index) async {
    final confirm = await confirmAction(
      context,
      title: 'Forget Quark ID',
      message: Errors.forgetQuarkIdPrompt,
      confirmLabel: 'Forget',
      keyPrefix: 'forget_identity',
    );
    if (confirm != true) return;
    await AppSettings.instance.forgetIdentity(_address(index));
  }

  /// Shows the new Quark ID presented by the forgotten Quark at [index] beside
  /// its previous Quark ID, and pins it only if the user trusts it (#4873).
  Future<void> _reviewIdentity(int index) async {
    final settings = AppSettings.instance;
    final address = _address(index);
    var presentedId = settings.pendingQuarkIdFor(address);
    if (presentedId == null) {
      try {
        final fetched = await IdentityService.fetchPendingIdentityForReview(
          address,
        );
        if (!mounted) return;
        if (fetched.unchanged) {
          showMessage(context, Errors.reviewQuarkIdUnchanged);
          return;
        }
        presentedId = fetched.identity.quarkId;
      } catch (e) {
        if (!mounted) return;
        showMessage(context, Errors.message(e, 'check the Quark ID'));
        return;
      }
    }
    if (!mounted) return;
    final previousId = settings.forgottenQuarkIdFor(address);
    final confirm = await QuarkWidget.showDialog<bool>(
      context,
      builder: (dialogContext) => ReviewQuarkIdDialog(
        presentedQuarkId: presentedId!,
        previousQuarkId: previousId,
        onTrust: () => Navigator.of(dialogContext).pop(true),
        onCancel: () => Navigator.of(dialogContext).pop(false),
      ),
    );
    if (confirm != true) return;
    await settings.confirmIdentity(address);
  }

  Future<void> _forgetCertificate(int index) async {
    final confirm = await confirmAction(
      context,
      title: 'Forget certificate',
      message:
          'Only do this if you reset or reinstalled your Quark. The app will '
          'show you the next certificate it presents, so you can check it '
          'before the app trusts it.',
      confirmLabel: 'Forget',
      keyPrefix: 'forget_certificate',
    );
    if (confirm != true) return;
    await AppSettings.instance.forgetCertificate(_address(index));
  }

  /// Shows the certificate the forgotten Quark at [index] presented, beside
  /// the one it used to be pinned to, and pins it only if the user trusts it.
  Future<void> _reviewCertificate(int index) async {
    final address = _address(index);
    final presented = AppSettings.instance.pendingCertificateFor(address);
    if (presented == null) return;
    final previous = AppSettings.instance.forgottenCertificateFor(address);
    final tokens = QuarkTokens.of(context);
    final confirm = await QuarkWidget.showDialog<bool>(
      context,
      builder: (context) => ConfirmDeleteDialog(
        title: 'Review certificate',
        keyPrefix: 'review_certificate',
        confirmLabel: 'Trust',
        destructive: false,
        onConfirm: () => Navigator.of(context).pop(true),
        onCancel: () => Navigator.of(context).pop(false),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              "Trust this certificate only if its fingerprint matches the "
              "one your Quark shows. If it doesn't, you may be on a network "
              'that is impersonating your Quark.',
            ),
            SizedBox(height: tokens.spacingSm),
            const Text('New fingerprint (SHA-256)'),
            SelectableText(formatCertificateFingerprint(presented)),
            if (previous != null) ...[
              SizedBox(height: tokens.spacingSm),
              const Text('Previous fingerprint'),
              SelectableText(formatCertificateFingerprint(previous)),
            ],
          ],
        ),
      ),
    );
    if (confirm != true) return;
    await AppSettings.instance.confirmCertificate(address);
  }

  Future<void> _remove(int index) async {
    final confirm = await confirmAction(
      context,
      title: 'Remove host',
      message: 'Are you sure you want to remove this host?',
      confirmLabel: 'Remove',
    );
    if (confirm != true) return;

    await AppSettings.instance.removeHost(index);
    _published();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final hosts = AppSettings.instance.hosts;
    final active = AppSettings.instance.activeIndex;

    return Column(
      mainAxisSize: MainAxisSize.min,
      // Matches the full-width sizing the Settings ListView used to give these
      // children directly.
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RadioGroup<int>(
          groupValue: active,
          onChanged: (v) {
            if (v == null) return;
            _setActive(v);
          },
          child: Column(
            children: hosts.asMap().entries.expand((e) {
              final idx = e.key;
              final host = e.value;
              final settings = AppSettings.instance;
              final quarkId = host.quarkId;
              final (
                identityNotice,
                identityNoticeKey,
              ) = settings.identityChangedFor(host.hostAddress)
                  ? (
                      Errors.quarkIdChanged(
                        expectedId: quarkId ?? '',
                        presentedId: settings.identityMismatchIdFor(
                          host.hostAddress,
                        ),
                      ),
                      'host_identity_changed_$idx',
                    )
                  : settings.pendingIdentityFor(host.hostAddress) != null ||
                        settings.forgottenIdentityFor(host.hostAddress) != null
                  ? (
                      Errors.quarkIdUnconfirmed(
                        presentedId: settings.pendingQuarkIdFor(
                          host.hostAddress,
                        ),
                      ),
                      'host_identity_unconfirmed_$idx',
                    )
                  : (null, null);
              final (
                certNotice,
                certNoticeKey,
              ) = settings.certificateChangedFor(host.hostAddress)
                  ? (Errors.certificateChanged, 'host_certificate_changed_$idx')
                  : settings.pendingCertificateFor(host.hostAddress) != null
                  ? (
                      Errors.certificateUnconfirmed,
                      'host_certificate_unconfirmed_$idx',
                    )
                  : (null, null);
              final hasExtraSubtitle =
                  quarkId != null ||
                  identityNotice != null ||
                  certNotice != null;
              void openMenu(Offset position) => showQuarkMenu(
                context,
                position: position,
                entries: _hostMenu(idx),
              );
              // A right-click (#2276) or a long press (#5731) on the row opens
              // the same menu as its button.
              return [
                if (idx > 0) const Divider(height: 1),
                GestureDetector(
                  key: ValueKey('host_row_$idx'),
                  // A pointer shortcut for the menu button, which is what a
                  // screen reader gets; left in, it reads as an unnamed tap.
                  excludeFromSemantics: true,
                  onLongPressStart: (details) =>
                      openMenu(details.globalPosition),
                  onSecondaryTapUp: (details) =>
                      openMenu(details.globalPosition),
                  // The row is the radio to a screen reader, named by the
                  // Quark it picks; the drawn radio would be a second,
                  // unnamed target for the same tap (#2603).
                  child: Semantics(
                    checked: idx == active,
                    inMutuallyExclusiveGroup: true,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      minTileHeight: kMinInteractiveDimension,
                      minVerticalPadding: tokens.spacingSm,
                      horizontalTitleGap: tokens.spacingSm,
                      leading: ExcludeSemantics(child: Radio<int>(value: idx)),
                      title: Text(
                        host.name,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: hasExtraSubtitle
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  host.hostAddress,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: tokens.mutedForeground,
                                  ),
                                ),
                                if (quarkId != null)
                                  Text(
                                    'Quark ID: $quarkId',
                                    key: ValueKey('host_quark_id_$idx'),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: tokens.mutedForeground,
                                    ),
                                  ),
                                if (identityNotice != null)
                                  Text(
                                    identityNotice,
                                    key: ValueKey(identityNoticeKey!),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.error,
                                    ),
                                  ),
                                if (certNotice != null)
                                  Text(
                                    certNotice,
                                    key: ValueKey(certNoticeKey!),
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.error,
                                    ),
                                  ),
                              ],
                            )
                          : Text(
                              host.hostAddress,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: tokens.mutedForeground,
                              ),
                            ),
                      trailing: QuarkMenuButton(
                        key: ValueKey('host_menu_$idx'),
                        tooltip: 'Actions for ${host.name}',
                        entries: _hostMenu(idx),
                      ),
                      onTap: () => _setActive(idx),
                    ),
                  ),
                ),
              ];
            }).toList(),
          ),
        ),
        SizedBox(height: tokens.spacingSm),
        // Filled, so it takes the theme's primary colors: an ElevatedButton has
        // no theme here and fell back to Material's pale default, easy to miss
        // beside the host rows (#2072). 48dp is the minimum touch target.
        FilledButton.icon(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(kMinInteractiveDimension),
          ),
          onPressed: () => _addOrEdit(),
          icon: const Icon(QuarkIcons.add),
          label: const Text('Add Quark'),
        ),
      ],
    );
  }
}
