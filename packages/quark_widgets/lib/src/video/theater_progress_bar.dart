import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// The thin bar under a started film, show or episode in the theater, filled
/// as far as it has been watched.
///
/// Shared by `TheaterPosterTile` and `TheaterSeasonList`'s rows; not
/// exported.
class TheaterProgressBar extends StatelessWidget {
  /// Creates the bar filled to [value], from 0 to 1.
  const TheaterProgressBar({required this.value, super.key});

  /// How far through the video, from 0 to 1.
  final double value;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return LinearProgressIndicator(
      value: value,
      minHeight: 3,
      color: tokens.primary,
      backgroundColor: Theme.of(context).colorScheme.outline,
      borderRadius: BorderRadius.circular(2),
      semanticsLabel: 'Watched ${(value * 100).round()}%',
    );
  }
}
