import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../models/guest_upload_link_item.dart';
import '../models/share_link_expiry.dart';
import '../theme/quark_tokens.dart';
import 'guest_upload_sheet/guest_upload_link_row.dart';

/// Dialog body for creating and managing write-only guest upload links on a
/// photo album (#4183).
///
/// Explains plainly that guests can only add photos and videos without signing
/// in (never see or delete others' photos), lets the owner control the target
/// album folder, pick an expiry (default 7 days via [ShareLinkExpiry]), pick a
/// photo limit (default 200 via [GuestUploadLimit]), create a link, and copy,
/// extend, or remove existing links while viewing who added how many photos.
///
/// Holds no domain state: [links], [defaultFolder], [isLoading], [isCreating],
/// [busyIds], and [error] flow in, and [onCreate], [onCopy], [onExtend], and
/// [onRevoke] flow out.
///
/// Key prefixes: `guest_upload_notice` on the plain privacy notice,
/// `guest_upload_folder_input` on the target folder field,
/// `guest_upload_expiry_<expiry>` on each expiry chip,
/// `guest_upload_limit_<limit>` on each photo-limit chip,
/// `guest_upload_create` on the Create upload link button,
/// `guest_upload_empty` when the album has no active links, plus each
/// [GuestUploadLinkRow]'s keys.
///
/// ```dart
/// GuestUploadSheet(
///   links: controller.toItems(),
///   defaultFolder: controller.defaultFolder,
///   onCreate: (expiry, folder, limit) => controller.create(
///     expiry: expiry,
///     relPath: folder,
///     maxUploads: limit.count,
///   ),
///   onCopy: (url) => copyToClipboard(context, url),
///   onExtend: (id, expiry) => controller.extend(id, expiry),
///   onRevoke: (id) => controller.revoke(id),
/// );
/// ```
class GuestUploadSheet extends StatefulWidget {
  /// Creates the album guest upload link sheet.
  const GuestUploadSheet({
    required this.links,
    required this.onCreate,
    required this.onCopy,
    required this.onExtend,
    required this.onRevoke,
    this.defaultFolder = '',
    this.isLoading = false,
    this.isCreating = false,
    this.busyIds = const {},
    this.error,
    this.copyUnavailableReason,
    super.key,
  });

  /// Existing guest upload links for this album, newest first.
  final List<GuestUploadLinkItem> links;

  /// Default folder path suggested for uploaded photos when the owner leaves
  /// the folder field unchanged.
  final String defaultFolder;

  /// Creates a new guest upload link with the selected [expiry], target
  /// [folderPath] (empty for the album's default folder), and photo [limit].
  final Future<void> Function(
    ShareLinkExpiry expiry,
    String folderPath,
    GuestUploadLimit limit,
  )
  onCreate;

  /// Copies a link URL to the clipboard.
  final Future<void> Function(String url) onCopy;

  /// Extends or updates the expiry of the link with `id`.
  final void Function(int id, ShareLinkExpiry expiry) onExtend;

  /// Revokes and removes the link with `id`.
  final ValueChanged<int> onRevoke;

  /// Whether the link list is loading. Shows a `QuarkLoader`.
  final bool isLoading;

  /// Whether a link creation request is currently in flight.
  final bool isCreating;

  /// IDs of links with an extend or remove request in flight.
  final Set<int> busyIds;

  /// A user-facing error message composed by the app, or null.
  final String? error;

  /// Why copying is unavailable right now, or null when copying works.
  final String? copyUnavailableReason;

  @override
  State<GuestUploadSheet> createState() => _GuestUploadSheetState();
}

class _GuestUploadSheetState extends State<GuestUploadSheet> {
  ShareLinkExpiry _selectedExpiry = ShareLinkExpiry.sevenDays;
  GuestUploadLimit _selectedLimit = GuestUploadLimit.twoHundred;
  late final TextEditingController _folderController;
  bool _folderEdited = false;

  @override
  void initState() {
    super.initState();
    _folderController = TextEditingController(text: widget.defaultFolder);
  }

  @override
  void didUpdateWidget(covariant GuestUploadSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_folderEdited &&
        widget.defaultFolder != oldWidget.defaultFolder &&
        _folderController.text != widget.defaultFolder) {
      _folderController.text = widget.defaultFolder;
    }
  }

  @override
  void dispose() {
    _folderController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final folder = _folderController.text.trim();
    await widget.onCreate(_selectedExpiry, folder, _selectedLimit);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final error = widget.error;
    final heading = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w600,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const ValueKey('guest_upload_notice'),
          padding: EdgeInsets.all(tokens.spacingSm),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerLow,
            borderRadius: BorderRadius.circular(tokens.radiusMd),
          ),
          child: Text(
            'People with this link can only add photos and videos to this '
            "album without signing in. They can't see other photos or delete "
            'anything.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        SizedBox(height: tokens.spacingMd),
        if (error != null) ...[
          Text(error, style: TextStyle(color: tokens.error)),
          SizedBox(height: tokens.spacingSm),
        ],
        if (widget.isLoading)
          Padding(
            padding: EdgeInsets.all(tokens.spacingLg),
            child: const Center(child: QuarkLoader()),
          )
        else ...[
          TextField(
            key: const ValueKey('guest_upload_folder_input'),
            controller: _folderController,
            enabled: !widget.isCreating,
            onChanged: (_) => _folderEdited = true,
            decoration: const InputDecoration(
              labelText: 'Album folder',
              helperText:
                  'Uploaded photos land in this folder inside your files.',
              prefixIcon: Icon(QuarkIcons.folder),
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
                  key: ValueKey('guest_upload_expiry_${expiry.name}'),
                  label: Text(expiry.label),
                  selected: _selectedExpiry == expiry,
                  onSelected: widget.isCreating
                      ? null
                      : (_) => setState(() => _selectedExpiry = expiry),
                ),
            ],
          ),
          SizedBox(height: tokens.spacingSm),
          Text(
            'Photo limit',
            style: theme.textTheme.labelMedium?.copyWith(
              color: tokens.mutedForeground,
            ),
          ),
          SizedBox(height: tokens.spacingXs),
          Wrap(
            spacing: tokens.spacingXs,
            runSpacing: tokens.spacingXs,
            children: [
              for (final limit in GuestUploadLimit.values)
                ChoiceChip(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('guest_upload_limit_${limit.name}'),
                  label: Text(limit.label),
                  selected: _selectedLimit == limit,
                  onSelected: widget.isCreating
                      ? null
                      : (_) => setState(() => _selectedLimit = limit),
                ),
            ],
          ),
          SizedBox(height: tokens.spacingMd),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              key: const ValueKey('guest_upload_create'),
              onPressed: widget.isCreating ? null : _submit,
              icon: widget.isCreating
                  ? const QuarkLoader(size: 16)
                  : const Icon(QuarkIcons.link, size: 18),
              label: const Text('Create upload link'),
            ),
          ),
          SizedBox(height: tokens.spacingMd),
          Text('Active upload links', style: heading),
          SizedBox(height: tokens.spacingXs),
          if (widget.links.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
              child: Text(
                'No guest upload links yet.',
                key: const ValueKey('guest_upload_empty'),
                style: TextStyle(color: tokens.mutedForeground),
              ),
            )
          else
            for (final link in widget.links) ...[
              const Divider(height: 1),
              GuestUploadLinkRow(
                link: link,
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
