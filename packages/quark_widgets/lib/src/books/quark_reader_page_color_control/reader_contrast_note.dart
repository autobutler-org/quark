import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The note under "Your own" in `QuarkReaderPageColorControl` when the text
/// and page colors are too close: it warns that the text may be hard to
/// read, and leaves the choice to the reader.
///
/// Key: `reader_contrast_note`.
class ReaderContrastNote extends StatelessWidget {
  /// Creates the note.
  const ReaderContrastNote({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Semantics(
      liveRegion: true,
      child: Row(
        key: const ValueKey('reader_contrast_note'),
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: tokens.spacingSm,
        children: [
          Icon(QuarkIcons.warning_amber, color: tokens.warning),
          const Expanded(
            child: Text(
              'This text may be hard to read on this page color. Try a darker '
              'text or a lighter page, or the other way round.',
            ),
          ),
        ],
      ),
    );
  }
}
