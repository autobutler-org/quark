import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_loader.dart';
import '../layout/quark_toolbar_scroller.dart';
import '../models/principal_item.dart';
import '../theme/quark_tokens.dart';
import 'quick_share_sheet/share_person_button.dart';

/// What tapping Share on a file or folder opens (#5873): the people at home as
/// a row of faces, and one button that sends the file to anyone else.
///
/// Tapping a face shares at once, through [onShare]. Once it lands the caller
/// passes [justShared], and a line says who can view the item, with an Undo.
/// Someone in [sharedKeys] already has access, so tapping them opens
/// **Manage access** instead, where it can be changed.
///
/// The send button reports its own bounds in global coordinates through
/// [onSend], where an iPad anchors the system share menu. It hands over the
/// file itself, never a link. [sendNote] is a quiet line beneath it, such as
/// one saying the file may include a location.
///
/// Everything finer, such as edit rights and links, is [managePanel], usually
/// a `ShareSheet`, folded under a **Manage access** row until [isManaging].
///
/// Each part is left out when its callback is null: someone who can only view
/// a file gets the send button alone.
///
/// Key prefixes: `quick_share_<kind>_<id>` on each face, `share_undo` on Undo,
/// `share_send_copy` on the send button, `share_send_cancel` on Cancel beside
/// it, `share_send_note` on the line under it, and `share_manage` on the
/// Manage access row.
///
/// ```dart
/// QuickShareSheet(
///   people: controller.people,
///   sharedKeys: controller.sharedKeys,
///   onShare: (person) => controller.share(person, AccessLevel.read),
///   onSend: sendCopy,
///   onManage: toggleManage,
/// );
/// ```
class QuickShareSheet extends StatelessWidget {
  /// Creates the sheet's content.
  const QuickShareSheet({
    this.people = const [],
    this.sharedKeys = const {},
    this.busyKeys = const {},
    this.isLoading = false,
    this.error,
    this.onShare,
    this.justShared,
    this.onUndo,
    this.onSend,
    this.isSending = false,
    this.sendProgress,
    this.onCancelSend,
    this.sendLabel,
    this.sendNote,
    this.sendFormat,
    this.onManage,
    this.isManaging = false,
    this.managePanel,
    super.key,
  });

  /// The accounts and groups to share with, in the order shown.
  final List<PrincipalItem> people;

  /// The [PrincipalItem.keySuffix] of everyone who can already open the item.
  final Set<String> sharedKeys;

  /// The [PrincipalItem.keySuffix] of everyone with a change in flight.
  final Set<String> busyKeys;

  /// Whether [people] is still loading, which shows a spinner in its place.
  final bool isLoading;

  /// A sentence saying why something failed, composed by the caller.
  final String? error;

  /// Shares with the tapped person. Null leaves the faces out.
  final ValueChanged<PrincipalItem>? onShare;

  /// Who was shared with last, for the line with Undo. Null hides it.
  final PrincipalItem? justShared;

  /// Takes the last share back. Null leaves Undo out.
  final VoidCallback? onUndo;

  /// Called with the send button's global bounds. Null leaves it out.
  final ValueChanged<Rect>? onSend;

  /// Whether the file is on its way, which shows progress on the button.
  final bool isSending;

  /// How much of the file is ready, 0 to 1, shown while [isSending]. Null
  /// shows a spinner.
  final double? sendProgress;

  /// Stops the sending. Null leaves Cancel out.
  final VoidCallback? onCancelSend;

  /// What the send button says, or null for "Send with another app". For a
  /// device where it does something else, such as saving the file.
  final String? sendLabel;

  /// A short line under the send button, or null for none.
  final String? sendNote;

  /// Says and changes what kind of file goes out, under the send button:
  /// usually a `QuarkChoiceMenu`. Null for a file that goes out as it is.
  final Widget? sendFormat;

  /// Opens or folds [managePanel]. Null leaves the row out.
  final VoidCallback? onManage;

  /// Whether [managePanel] shows.
  final bool isManaging;

  /// The full controls over who has access.
  final Widget? managePanel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final muted = TextStyle(color: tokens.mutedForeground);
    final error = this.error;
    final onShare = this.onShare;
    final justShared = this.justShared;
    final onUndo = this.onUndo;
    final onSend = this.onSend;
    final sendNote = this.sendNote;
    final sendFormat = this.sendFormat;
    final sendProgress = this.sendProgress;
    final onCancelSend = this.onCancelSend;
    final onManage = this.onManage;
    final managePanel = this.managePanel;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        if (isLoading)
          const SizedBox(height: 92, child: Center(child: QuarkLoader()))
        else if (onShare != null && people.isNotEmpty)
          QuarkToolbarScroller(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final person in people)
                  SharePersonButton(
                    principal: person,
                    hasAccess: sharedKeys.contains(person.keySuffix),
                    isBusy: busyKeys.contains(person.keySuffix),
                    onTap: () {
                      if (!sharedKeys.contains(person.keySuffix)) {
                        onShare(person);
                      } else if (!isManaging) {
                        onManage?.call();
                      }
                    },
                  ),
              ],
            ),
          ),
        if (justShared != null)
          Semantics(
            liveRegion: true,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    justShared.isBuiltin
                        ? 'Everyone on this Quark can view this'
                        : '${justShared.name} can view this',
                  ),
                ),
                if (onUndo != null)
                  TextButton(
                    key: const ValueKey('share_undo'),
                    onPressed: busyKeys.contains(justShared.keySuffix)
                        ? null
                        : onUndo,
                    child: const Text('Undo'),
                  ),
              ],
            ),
          ),
        if (error != null) Text(error, style: TextStyle(color: tokens.error)),
        if (onSend != null) ...[
          Row(
            children: [
              Expanded(
                child: Builder(
                  builder: (buttonContext) => FilledButton.icon(
                    key: const ValueKey('share_send_copy'),
                    onPressed: isSending
                        ? null
                        : () {
                            final box = buttonContext.findRenderObject();
                            onSend(
                              box is RenderBox && box.hasSize
                                  ? box.localToGlobal(Offset.zero) & box.size
                                  : Rect.zero,
                            );
                          },
                    icon: isSending
                        ? sendProgress == null
                              ? const QuarkLoader(size: 18)
                              : SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    value: sendProgress,
                                    strokeWidth: 2,
                                  ),
                                )
                        : const Icon(QuarkIcons.share_outlined),
                    label: Text(
                      !isSending
                          ? sendLabel ?? 'Send with another app'
                          : sendProgress == null
                          ? 'Getting it ready…'
                          : 'Getting it ready… ${(sendProgress * 100).floor()}%',
                    ),
                  ),
                ),
              ),
              if (isSending && onCancelSend != null) ...[
                SizedBox(width: tokens.spacingSm),
                TextButton(
                  key: const ValueKey('share_send_cancel'),
                  onPressed: onCancelSend,
                  child: const Text('Cancel'),
                ),
              ],
            ],
          ),
          if (sendFormat != null) Center(child: sendFormat),
          if (sendNote != null)
            Text(
              sendNote,
              key: const ValueKey('share_send_note'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.merge(muted),
            ),
        ],
        if (onManage != null)
          ListTile(
            key: const ValueKey('share_manage'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Manage access'),
            trailing: Icon(
              isManaging ? QuarkIcons.expand_less : QuarkIcons.expand_more,
              color: tokens.mutedForeground,
            ),
            onTap: onManage,
          ),
        if (isManaging && managePanel != null) managePanel,
      ],
    );
  }
}
