import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../layout/quark_bar_chip.dart';
import '../../layout/quark_bar_icon_button.dart';
import '../../theme/quark_tokens.dart';

/// The footer bar under a presentation slide: previous and next buttons, a
/// slide counter, and the speaker notes toggle.
class PresentationNavBar extends StatelessWidget {
  /// Creates the navigation bar for [currentIndex] of [slideCount].
  const PresentationNavBar({
    required this.currentIndex,
    required this.slideCount,
    required this.notesOpen,
    this.onPrevious,
    this.onNext,
    this.onToggleNotes,
    super.key,
  });

  /// The 0-based index of the active slide.
  final int currentIndex;

  /// Total number of slides.
  final int slideCount;

  /// Whether the speaker notes panel is currently open.
  final bool notesOpen;

  /// Steps to the previous slide; null on the first slide.
  final VoidCallback? onPrevious;

  /// Steps to the next slide; null on the last slide.
  final VoidCallback? onNext;

  /// Shows or hides the speaker notes panel.
  final VoidCallback? onToggleNotes;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final notesTooltip = notesOpen
        ? 'Hide speaker notes'
        : 'Show speaker notes';
    return Container(
      key: const ValueKey('presentation_nav_bar'),
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacingSm,
        vertical: tokens.spacingXs,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < QuarkBarChip.compactBreakpoint;
          return Row(
            children: [
              QuarkBarIconButton(
                key: const ValueKey('presentation_prev'),
                icon: QuarkIcons.chevron_left,
                tooltip: 'Previous slide',
                onPressed: onPrevious,
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: tokens.spacingXs),
                  child: Text(
                    'Slide ${currentIndex + 1} of $slideCount',
                    key: const ValueKey('presentation_counter'),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.bodyMedium?.copyWith(color: tokens.foreground),
                  ),
                ),
              ),
              QuarkBarIconButton(
                key: const ValueKey('presentation_next'),
                icon: QuarkIcons.chevron_right,
                tooltip: 'Next slide',
                onPressed: onNext,
              ),
              if (onToggleNotes != null) ...[
                SizedBox(width: tokens.spacingXs),
                if (compact)
                  QuarkBarIconButton(
                    key: const ValueKey('presentation_notes_toggle'),
                    icon: QuarkIcons.notes_rounded,
                    tooltip: notesTooltip,
                    selected: notesOpen,
                    onPressed: onToggleNotes,
                  )
                else
                  QuarkBarChip(
                    key: const ValueKey('presentation_notes_toggle'),
                    icon: QuarkIcons.notes_rounded,
                    label: 'Speaker notes',
                    tooltip: notesTooltip,
                    active: notesOpen,
                    onPressed: onToggleNotes,
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}
