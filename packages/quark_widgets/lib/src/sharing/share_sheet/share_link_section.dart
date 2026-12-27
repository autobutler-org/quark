import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../core/quark_loader.dart';
import '../../models/share_link_expiry.dart';
import '../../models/share_link_item.dart';
import '../../theme/quark_tokens.dart';
import '../share_links_card/share_link_row.dart';

/// The part of a [ShareSheet] that creates and manages expiring public share
/// links for one file or folder (#1338).
///
/// Defaults to **7 days** so links expire safely unless the user picks another
/// duration, with an optional password field and a list of existing links for
/// this item where each can be copied, extended, or removed.
///
/// A part of [ShareSheet], tested through it.
///
/// Keys: `share_link_expiry_<expiry>` on each expiry chip,
/// `share_link_password` on the optional password field, `share_link_create`
/// on the Create link button, plus each [ShareLinkRow]'s keys.
class ShareLinkSection extends StatefulWidget {
  /// Creates the share link section.
  const ShareLinkSection({
    required this.links,
    required this.onCreate,
    required this.onCopy,
    required this.onExtend,
    required this.onRevoke,
    this.isCreating = false,
    this.busyIds = const {},
    this.copyUnavailableReason,
    super.key,
  });

  /// Existing public links for this file or folder, newest first.
  final List<ShareLinkItem> links;

  /// Creates a link with the chosen expiry and optional password.
  final Future<void> Function(ShareLinkExpiry expiry, String password) onCreate;

  /// Copies a link URL to the clipboard.
  final Future<void> Function(String url) onCopy;

  /// Extends or updates the expiry of the link with `id`.
  final void Function(int id, ShareLinkExpiry expiry) onExtend;

  /// Removes the link with `id`.
  final ValueChanged<int> onRevoke;

  /// Whether a link creation request is currently in flight.
  final bool isCreating;

  /// IDs of links with an extend or remove request in flight.
  final Set<int> busyIds;

  /// Why copying is unavailable right now, or null when copying works.
  final String? copyUnavailableReason;

  @override
  State<ShareLinkSection> createState() => _ShareLinkSectionState();
}

class _ShareLinkSectionState extends State<ShareLinkSection> {
  ShareLinkExpiry _selectedExpiry = ShareLinkExpiry.sevenDays;
  final TextEditingController _passwordController = TextEditingController();

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final password = _passwordController.text;
    await widget.onCreate(_selectedExpiry, password);
    if (mounted) {
      _passwordController.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Share link',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        SizedBox(height: tokens.spacingXs / 2),
        Text(
          'Anyone with this link can view or download this item without '
          'signing in.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: tokens.mutedForeground,
          ),
        ),
        SizedBox(height: tokens.spacingSm),
        Text(
          'Link expires after',
          style: theme.textTheme.labelMedium?.copyWith(
            color: tokens.mutedForeground,
          ),
        ),
        SizedBox(height: tokens.spacingXs),
        Wrap(
          spacing: tokens.spacingXs,
          runSpacing: tokens.spacingXs,
          children: [
            for (final expiry in ShareLinkExpiry.values)
              ChoiceChip(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('share_link_expiry_${expiry.name}'),
                label: Text(expiry.label),
                selected: _selectedExpiry == expiry,
                onSelected: widget.isCreating
                    ? null
                    : (_) => setState(() => _selectedExpiry = expiry),
              ),
          ],
        ),
        SizedBox(height: tokens.spacingSm),
        TextField(
          key: const ValueKey('share_link_password'),
          controller: _passwordController,
          enabled: !widget.isCreating,
          obscureText: true,
          decoration: const InputDecoration(
            labelText: 'Password (optional)',
            helperText: 'Add a password if you want extra protection.',
            prefixIcon: Icon(QuarkIcons.lock_outline),
          ),
        ),
        SizedBox(height: tokens.spacingSm),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.icon(
            key: const ValueKey('share_link_create'),
            onPressed: widget.isCreating ? null : _submit,
            icon: widget.isCreating
                ? const QuarkLoader(size: 16)
                : const Icon(QuarkIcons.link, size: 18),
            label: const Text('Create link'),
          ),
        ),
        if (widget.links.isNotEmpty) ...[
          SizedBox(height: tokens.spacingSm),
          for (final link in widget.links) ...[
            const Divider(height: 1),
            ShareLinkRow(
              link: link,
              showTargetName: false,
              isBusy: widget.busyIds.contains(link.id),
              onCopy: widget.onCopy,
              onExtend: (expiry) => widget.onExtend(link.id, expiry),
              onRevoke: () => widget.onRevoke(link.id),
              copyUnavailableReason: widget.copyUnavailableReason,
            ),
          ],
        ],
      ],
    );
  }
}
