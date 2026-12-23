import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The search field above the open channel's messages (#2429), with a line
/// under it saying what was searched.
///
/// Chat is end-to-end encrypted, so the search runs on this device over the
/// messages it has loaded and decrypted, or with [searchesSaved] the ones it
/// has saved, and the line says so rather than reading as a search of the
/// whole channel: [scopeText] or [savedScopeText] before a query, then how
/// many match. While [hasOlder], a button beside it loads the page before the
/// oldest, or saves every older message, so the search reaches further back.
/// [error] says why that failed.
///
/// The caller holds the query: [onChanged] fires as it is typed, and the
/// caller filters the list and passes back [matchCount].
///
/// Keys: `chat_search_field` on the field, `chat_search_status` on the line
/// under it, `chat_search_load_older` on the button that loads older
/// messages, `chat_search_error` on [error], and `chat_search_close` on the
/// close button.
class ChatSearchBar extends StatelessWidget {
  /// Creates the bar, reporting [matchCount] matches.
  const ChatSearchBar({
    required this.matchCount,
    required this.hasOlder,
    required this.isLoadingOlder,
    required this.onChanged,
    required this.onLoadOlder,
    required this.onClose,
    this.searchesSaved = false,
    this.isChecking = false,
    this.error,
    super.key,
  });

  /// What the line under the field says before anything is typed.
  static const scopeText =
      'Search runs on this device, over the messages loaded here. The Quark '
      'never sees what you search for.';

  /// [scopeText] with [searchesSaved].
  static const savedScopeText =
      'Search runs on this device, over the messages saved here. The Quark '
      'never sees what you search for.';

  /// How many messages match; null with nothing typed.
  final int? matchCount;

  /// Whether the channel may hold messages older than the ones loaded.
  final bool hasOlder;

  /// Whether older messages are loading, or being saved.
  final bool isLoadingOlder;

  /// Fires with the query as it is typed.
  final ValueChanged<String> onChanged;

  /// Loads the page of messages before the oldest loaded, or with
  /// [searchesSaved] saves every older one.
  final VoidCallback onLoadOlder;

  /// Closes the search.
  final VoidCallback onClose;

  /// Whether the search covers the messages saved on this device, rather than
  /// only the ones loaded.
  final bool searchesSaved;

  /// Whether older saved messages are still being checked, so [matchCount]
  /// may grow.
  final bool isChecking;

  /// A sentence saying why older messages weren't saved, composed by the
  /// caller.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    final where = isChecking
        ? ' so far. Still checking older messages.'
        : ' in the messages ${searchesSaved ? 'saved' : 'loaded'} on this '
              'device.';
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingMd,
        vertical: tokens.spacingXs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('chat_search_field'),
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onChanged: onChanged,
                  decoration: const InputDecoration(
                    hintText: 'Search this channel',
                    prefixIcon: Icon(QuarkIcons.search, size: 20),
                    isDense: true,
                  ),
                ),
              ),
              SizedBox(width: tokens.spacingSm),
              QuarkBarIconButton(
                key: const ValueKey('chat_search_close'),
                icon: QuarkIcons.close,
                tooltip: 'Close search',
                onPressed: onClose,
              ),
            ],
          ),
          // A Wrap, so on a phone the button drops under the line instead of
          // squeezing it.
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: tokens.spacingSm,
            children: [
              Text(
                switch (matchCount) {
                  null => searchesSaved ? savedScopeText : scopeText,
                  0 => 'No matches$where',
                  1 => '1 match$where',
                  final count => '$count matches$where',
                },
                key: const ValueKey('chat_search_status'),
                style: TextStyle(color: tokens.mutedForeground, fontSize: 12),
              ),
              if (hasOlder)
                TextButton(
                  key: const ValueKey('chat_search_load_older'),
                  onPressed: isLoadingOlder ? null : onLoadOlder,
                  child: isLoadingOlder
                      ? const QuarkLoader(size: 16)
                      : Text(
                          searchesSaved
                              ? 'Save older messages'
                              : 'Load older messages',
                        ),
                ),
            ],
          ),
          if (error != null)
            Text(
              error,
              key: const ValueKey('chat_search_error'),
              style: TextStyle(color: tokens.error, fontSize: 12),
            ),
        ],
      ),
    );
  }
}
