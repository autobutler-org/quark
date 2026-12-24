import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/chat_saved_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_saved_message_list/saved_message_row.dart';

/// The reader's own saved messages (#3562), most recently saved first, one
/// `SavedMessageRow` each: the message's line, or a note while it waits for
/// its key, over the channel it was posted in and the day it was sent.
///
/// The list is private to the reader, and says so at its head. Tapping a row
/// calls [onOpen] with it, for the caller to go to the message where it was
/// posted; [onRemove] takes one off. [saved] is drawn in the order given.
///
/// Loading, the error and the empty list are explicit: [isLoading] with no
/// rows shows a loader, [error] shows in place of the rows, and no rows
/// says how to save one. With [hasMore], a "Load more" button at the foot
/// calls [onLoadMore], or a loader stands there while [isLoading].
///
/// The list fills its parent and scrolls on its own, so it sits in a pane or
/// a sheet. Nothing animates.
///
/// Key prefixes: `saved_row_<messageId>` on each row, `saved_remove_<messageId>`
/// on its remove button, `saved_list_load_more` on the Load more button,
/// `saved_list_loading` on a loader, `saved_list_error` on the error and
/// `saved_list_empty` on the empty state.
///
/// ```dart
/// QuarkSavedMessageList(
///   saved: controller.items,
///   isLoading: controller.isLoading,
///   hasMore: controller.hasMore,
///   onLoadMore: () => controller.load(more: true),
///   onOpen: (item) => context.go(AppRoutes.chatChannel(item.channelId)),
///   onRemove: controller.remove,
/// );
/// ```
class QuarkSavedMessageList extends StatelessWidget {
  /// Creates the list of [saved].
  const QuarkSavedMessageList({
    required this.saved,
    required this.onOpen,
    this.onRemove,
    this.isLoading = false,
    this.error,
    this.hasMore = false,
    this.onLoadMore,
    this.householdEmoji = const {},
    super.key,
  });

  /// The saved messages, in the order to show them.
  final List<ChatSavedItem> saved;

  /// Called with a row's message when it is tapped.
  final ValueChanged<ChatSavedItem> onOpen;

  /// Called with a row's message id when its remove button is pressed. Null
  /// leaves the buttons out.
  final ValueChanged<String>? onRemove;

  /// Whether a page is loading.
  final bool isLoading;

  /// A sentence saying why the list could not be loaded, composed by the
  /// caller. Shown in place of the rows.
  final String? error;

  /// Whether there are older saves to load.
  final bool hasMore;

  /// Loads the next page. Null leaves the Load more button out.
  final VoidCallback? onLoadMore;

  /// The household's own emoji by name (#5366), each with its picture, drawn in
  /// each message's line.
  final Map<String, ImageProvider> householdEmoji;

  /// The line at the head of the list.
  static const String privacyNote = 'Only you can see what you save.';

  /// The empty state's headline.
  static const String emptyTitle = 'Nothing saved yet';

  /// The empty state's hint, saying how to save one.
  static const String emptyHint =
      'Open a message\'s menu and choose Save to find it here.';

  /// What a row says in place of a message that can't be shown yet.
  static const String waitingText = 'Waiting for the key to this message';

  /// A row's remove button's tooltip.
  static const String removeTooltip = 'Remove from saved';

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final onRemove = this.onRemove;
    final onLoadMore = this.onLoadMore;
    const loader = Padding(
      padding: EdgeInsets.all(16),
      child: Center(child: QuarkLoader(key: ValueKey('saved_list_loading'))),
    );

    return ListView(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingMd,
            vertical: tokens.spacingXs,
          ),
          child: Text(
            privacyNote,
            style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
          ),
        ),
        if (error != null)
          Padding(
            padding: EdgeInsets.all(tokens.spacingMd),
            child: Text(
              error,
              key: const ValueKey('saved_list_error'),
              style: TextStyle(color: tokens.error),
            ),
          )
        else if (saved.isEmpty && isLoading)
          loader
        else if (saved.isEmpty)
          const EmptyStateWidget(
            key: ValueKey('saved_list_empty'),
            icon: QuarkIcons.saved_message,
            headline: emptyTitle,
            subtext: emptyHint,
          )
        else ...[
          for (final item in saved)
            SavedMessageRow(
              key: ValueKey('saved_row_${item.messageId}'),
              item: item,
              householdEmoji: householdEmoji,
              onTap: () => onOpen(item),
              onRemove: onRemove == null
                  ? null
                  : () => onRemove(item.messageId),
            ),
          if (hasMore && isLoading)
            loader
          else if (hasMore && onLoadMore != null)
            Center(
              child: TextButton(
                key: const ValueKey('saved_list_load_more'),
                onPressed: onLoadMore,
                child: const Text('Load more'),
              ),
            ),
        ],
      ],
    );
  }
}
