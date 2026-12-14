import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// How a batch edit is saved, shared by the dialogs that edit many photos at
/// once (#4205, #4197): **Save over photos**, with each original kept so
/// every photo reverts on its own, or **Save as copies**, and a line saying
/// what the choice means.
///
/// [asCopies] in, [onChanged] out. The two segments are keyed
/// `<keyPrefix>_over` and `<keyPrefix>_copies`.
class PhotoSaveModeChoice extends StatelessWidget {
  /// Creates the choice, keyed from [keyPrefix].
  const PhotoSaveModeChoice({
    required this.asCopies,
    required this.onChanged,
    required this.keyPrefix,
    super.key,
  });

  /// Whether each edit is saved as a new photo rather than over the photo.
  final bool asCopies;

  /// Called with true for Save as copies and false for Save over photos.
  final ValueChanged<bool> onChanged;

  /// The start of each segment's key.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<bool>(
          segments: [
            ButtonSegment(
              value: false,
              label: Text(
                'Save over photos',
                key: ValueKey('${keyPrefix}_over'),
              ),
            ),
            ButtonSegment(
              value: true,
              label: Text(
                'Save as copies',
                key: ValueKey('${keyPrefix}_copies'),
              ),
            ),
          ],
          selected: {asCopies},
          showSelectedIcon: false,
          onSelectionChanged: (value) => onChanged(value.single),
        ),
        SizedBox(height: tokens.spacingXs),
        Text(
          asCopies
              ? 'Each edit is saved as a new photo beside its own.'
              : 'Each original is kept, so every photo can be reverted on '
                    'its own.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
