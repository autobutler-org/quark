import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';
import 'event_details_line.dart';

/// The place row of `CalendarEventDetails`: plain text when [onOpenPlace] is
/// null, or a tappable 48dp target that calls [onOpenPlace] with [place] so
/// the caller can open it in the device's maps app (#4823).
///
/// Key prefixes: `event_details_place` on the tappable row or text.
class EventDetailsPlace extends StatelessWidget {
  /// Creates the place row for [place].
  const EventDetailsPlace({
    required this.place,
    required this.style,
    this.onOpenPlace,
    super.key,
  });

  /// Where the event happens.
  final String place;

  /// Base text style for [place].
  final TextStyle style;

  /// Called with [place] when tapped. Null leaves it plain text.
  final ValueChanged<String>? onOpenPlace;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final open = onOpenPlace;
    if (open == null) {
      return EventDetailsLine(
        icon: QuarkIcons.location_on_outlined,
        child: Text(
          place,
          key: const ValueKey('event_details_place'),
          style: style,
        ),
      );
    }
    final radius = BorderRadius.circular(tokens.radiusSm);
    return Tooltip(
      message: 'Open in Maps',
      excludeFromSemantics: true,
      child: Semantics(
        hint: 'Opens in Maps',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: const ValueKey('event_details_place'),
            onTap: () => open(place),
            borderRadius: radius,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      QuarkIcons.location_on_outlined,
                      size: 20,
                      color: tokens.primary,
                    ),
                    SizedBox(width: tokens.spacingMd),
                    Expanded(
                      child: Text(
                        place,
                        style: style.copyWith(
                          color: tokens.primary,
                          decoration: TextDecoration.underline,
                          decorationColor: tokens.primary,
                        ),
                      ),
                    ),
                    SizedBox(width: tokens.spacingSm),
                    Icon(
                      QuarkIcons.open_in_new,
                      size: 16,
                      color: tokens.primary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
