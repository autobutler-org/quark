import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/auto_add_log_item.dart';
import '../theme/quark_tokens.dart';

/// The photos an album's auto-add rule put in it, most recent first, each
/// with the day it was added: the rule's log.
///
/// Holds nothing: the photos, whether they are loading, and an error sentence
/// the caller composed come in. It lays itself out as a column, so give it to
/// a scroll view.
///
/// Key prefix: `auto_add_log_<id>` on each row.
///
/// ```dart
/// AutoAddLogList(
///   photos: controller.autoAdded,
///   isLoading: controller.autoAddedLoading,
/// );
/// ```
class AutoAddLogList extends StatelessWidget {
  /// Creates the list over [photos].
  const AutoAddLogList({
    required this.photos,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The photos the rule added, most recent first.
  final List<AutoAddLogItem> photos;

  /// Whether the photos are still loading.
  final bool isLoading;

  /// The caller's sentence about a failed load, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final localizations = MaterialLocalizations.of(context);
    final error = this.error;
    final hint = TextStyle(color: tokens.mutedForeground);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Added by the rule',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        SizedBox(height: tokens.spacingSm),
        if (isLoading)
          const Center(child: QuarkLoader(size: 20))
        else if (error != null)
          Text(error, style: TextStyle(color: tokens.error))
        else if (photos.isEmpty)
          Text('The rule has not added any photos yet.', style: hint)
        else
          for (final photo in photos)
            ListTile(
              key: ValueKey('auto_add_log_${photo.id}'),
              contentPadding: EdgeInsets.zero,
              title: Text(photo.name, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  if (photo.folder.isNotEmpty) photo.folder,
                  'added ${localizations.formatShortDate(photo.addedAt)}',
                ].join(' · '),
                overflow: TextOverflow.ellipsis,
              ),
            ),
      ],
    );
  }
}
