import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// The mark on a watched film, show or episode in the theater: a check in a
/// filled circle, read as "Watched" by a screen reader.
///
/// Shared by `TheaterPosterTile` and `TheaterSeasonList`'s rows; not
/// exported.
class TheaterWatchedMark extends StatelessWidget {
  /// Creates the mark.
  const TheaterWatchedMark({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      label: 'Watched',
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.primary,
          shape: BoxShape.circle,
        ),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Icon(
            QuarkIcons.check,
            size: 14,
            color: tokens.primaryForeground,
          ),
        ),
      ),
    );
  }
}
