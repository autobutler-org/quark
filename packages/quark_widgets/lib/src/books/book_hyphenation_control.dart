import 'package:material_ui/material_ui.dart';

import '../models/book_hyphenation.dart';
import '../models/book_reader_style.dart';

/// Plain-language switch for automatic hyphenation of justified book text in
/// the reader's "Text and page" panel (#4858).
///
/// Renders a single accessible switch row titled **Hyphenate words**. When
/// [textAlign] is [BookTextAlign.justify] and [availability] is
/// [BookHyphenationAvailability.available], its subtitle reads *"Split long
/// words at the end of a line"*. When inactive on the current screen, it shows
/// an honest quiet caption rather than acting as a silent no-op.
///
/// Key: `reader_hyphenate_switch`.
///
/// ```dart
/// QuarkReaderHyphenationControl(
///   enabled: settings.hyphenate,
///   textAlign: settings.textAlign,
///   availability: controller.hyphenationAvailability,
///   onChanged: controller.setHyphenate,
/// );
/// ```
class QuarkReaderHyphenationControl extends StatelessWidget {
  /// Creates the hyphenation toggle control.
  const QuarkReaderHyphenationControl({
    required this.enabled,
    required this.textAlign,
    required this.onChanged,
    this.availability = BookHyphenationAvailability.available,
    super.key,
  });

  /// Whether automatic hyphenation is turned on in the reader's settings.
  final bool enabled;

  /// The current body text alignment; automatic hyphenation only applies to
  /// [BookTextAlign.justify].
  final BookTextAlign textAlign;

  /// Whether hyphenation patterns and platform rendering are available for the
  /// currently open book.
  final BookHyphenationAvailability availability;

  /// Called when the reader toggles the switch.
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final bool interactive;
    final String subtitle;
    if (availability == BookHyphenationAvailability.unsupportedPlatform) {
      interactive = false;
      subtitle = 'Not available in the browser yet';
    } else if (textAlign != BookTextAlign.justify) {
      interactive = false;
      subtitle = 'Used when alignment is Justified';
    } else if (availability ==
        BookHyphenationAvailability.unsupportedLanguage) {
      interactive = true;
      subtitle = "Not available for this book's language";
    } else {
      interactive = true;
      subtitle = 'Split long words at the end of a line';
    }

    return SwitchListTile(
      key: const ValueKey('reader_hyphenate_switch'),
      contentPadding: EdgeInsets.zero,
      title: const Text('Hyphenate words'),
      subtitle: Text(subtitle),
      value: enabled,
      onChanged: interactive ? onChanged : null,
    );
  }
}
