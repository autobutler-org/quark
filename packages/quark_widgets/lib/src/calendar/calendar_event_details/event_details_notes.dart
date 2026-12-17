import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';
import 'event_note_links.dart';

/// Renders an event's plain-text [notes] with tappable web links and phone
/// numbers (#4823).
///
/// With [onOpenLink] set, web addresses found by [EventNoteLinks] are drawn in
/// the primary color with an underline and call [onOpenLink] with their [Uri].
/// With [onCallPhone] set, phone numbers are styled the same way and call
/// [onCallPhone] with their normalized number. Neither callback launches
/// anything itself.
///
/// Stateful only to own and dispose its [TapGestureRecognizer]s.
class EventDetailsNotes extends StatefulWidget {
  /// Creates the notes text for [text].
  const EventDetailsNotes({
    required this.text,
    required this.style,
    this.onOpenLink,
    this.onCallPhone,
    super.key,
  });

  /// The event's notes text.
  final String text;

  /// Base text style for non-link text.
  final TextStyle style;

  /// Called with a link's [Uri] when tapped; null leaves links unstyled.
  final ValueChanged<Uri>? onOpenLink;

  /// Called with a phone number's normalized digits when tapped; null leaves
  /// phone numbers unstyled.
  final ValueChanged<String>? onCallPhone;

  @override
  State<EventDetailsNotes> createState() => _EventDetailsNotesState();
}

class _EventDetailsNotesState extends State<EventDetailsNotes> {
  List<EventNoteSpan> _spans = const [];
  List<TapGestureRecognizer> _recognizers = const [];

  @override
  void initState() {
    super.initState();
    _rebuildSpans();
  }

  @override
  void didUpdateWidget(EventDetailsNotes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        (oldWidget.onOpenLink == null) != (widget.onOpenLink == null) ||
        (oldWidget.onCallPhone == null) != (widget.onCallPhone == null)) {
      _disposeRecognizers();
      _rebuildSpans();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _rebuildSpans() {
    _spans = EventNoteLinks.findIn(
      widget.text,
      includeLinks: widget.onOpenLink != null,
      includePhones: widget.onCallPhone != null,
    );
    _recognizers = [
      for (final span in _spans)
        TapGestureRecognizer()
          ..onTap = () {
            switch (span) {
              case EventNoteUrl(:final uri):
                widget.onOpenLink?.call(uri);
              case EventNotePhone(:final number):
                widget.onCallPhone?.call(number);
            }
          },
    ];
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_spans.isEmpty) {
      return Text(widget.text, style: widget.style);
    }
    final tokens = QuarkTokens.of(context);
    final linkStyle = widget.style.copyWith(
      color: tokens.primary,
      decoration: TextDecoration.underline,
      decorationColor: tokens.primary,
    );

    final children = <InlineSpan>[];
    var cursor = 0;
    for (final (i, span) in _spans.indexed) {
      if (span.start > cursor) {
        children.add(TextSpan(text: widget.text.substring(cursor, span.start)));
      }
      children.add(
        TextSpan(
          text: widget.text.substring(span.start, span.end),
          style: linkStyle,
          mouseCursor: SystemMouseCursors.click,
          recognizer: _recognizers[i],
        ),
      );
      cursor = span.end;
    }
    if (cursor < widget.text.length) {
      children.add(TextSpan(text: widget.text.substring(cursor)));
    }

    return Text.rich(TextSpan(style: widget.style, children: children));
  }
}
