import 'package:material_ui/material_ui.dart';

import '../../models/book_lookup_item.dart';
import '../../theme/quark_tokens.dart';

/// Renders one part-of-speech section and its numbered senses inside
/// `QuarkBookLookupSheet`.
class BookLookupSheetEntry extends StatelessWidget {
  /// Creates a part-of-speech entry block.
  const BookLookupSheetEntry({
    required this.posIndex,
    required this.entry,
    required this.maxSenses,
    required this.expanded,
    required this.bodyStyle,
    required this.mutedStyle,
    required this.posStyle,
    super.key,
  });

  /// Zero-based index of this part-of-speech group for deterministic keys.
  final int posIndex;

  /// The part-of-speech heading and senses to display.
  final BookLookupEntryItem entry;

  /// Maximum number of senses to show from [entry].
  final int maxSenses;

  /// Whether examples and synonyms are revealed beneath each sense.
  final bool expanded;

  /// Text style for sense glosses.
  final TextStyle bodyStyle;

  /// Text style for examples and synonyms.
  final TextStyle mutedStyle;

  /// Text style for the part-of-speech heading.
  final TextStyle posStyle;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final visibleCount = entry.senses.length < maxSenses
        ? entry.senses.length
        : maxSenses;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingXs,
      children: [
        Text(entry.pos, style: posStyle),
        for (var i = 0; i < visibleCount; i++)
          Padding(
            key: ValueKey('book_lookup_sense_${posIndex}_$i'),
            padding: EdgeInsets.only(bottom: tokens.spacingXs),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 2,
              children: [
                Text('${i + 1}. ${entry.senses[i].gloss}', style: bodyStyle),
                if (expanded &&
                    (entry.senses[i].example?.trim().isNotEmpty ?? false))
                  Padding(
                    padding: EdgeInsetsDirectional.only(
                      start: tokens.spacingMd,
                    ),
                    child: Text(
                      '“${entry.senses[i].example!.trim()}”',
                      style: mutedStyle.copyWith(fontStyle: FontStyle.italic),
                    ),
                  ),
                if (expanded && entry.senses[i].synonyms.isNotEmpty)
                  Padding(
                    padding: EdgeInsetsDirectional.only(
                      start: tokens.spacingMd,
                    ),
                    child: Text(
                      'Synonyms: ${entry.senses[i].synonyms.join(', ')}',
                      style: mutedStyle,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
