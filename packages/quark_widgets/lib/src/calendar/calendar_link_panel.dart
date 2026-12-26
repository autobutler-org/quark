import 'package:material_ui/material_ui.dart';

import '../core/copy_button.dart';
import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// The calendar link another calendar app subscribes to, and what its owner
/// can do with it (#4872): get one, copy it, make a new one, or turn it off.
///
/// The Quark keeps only a fingerprint of the link, so the link itself is
/// shown once, right after it is made: pass it as [url] then and leave it null
/// afterwards. With [enabled] and no [url] the panel says the link is on,
/// when it was last read ([lastRead]), and how to get a fresh one. With
/// [changed] it opens with "Your calendar link changed. Copy the new one.",
/// for a person whose old link stopped working.
///
/// Data in, callbacks out: the caller makes and turns off the link, asks
/// before either if it wants to, and copies the text. [busy] greys out the
/// buttons while one of those is under way.
///
/// Key prefixes: `calendar_link_get`, `calendar_link_copy`,
/// `calendar_link_new`, `calendar_link_turn_off`, and
/// `calendar_link_changed` on the notice.
///
/// ```dart
/// CalendarLinkPanel(
///   enabled: true,
///   url: 'https://quark.local/api/v1/calendar/ical?calendarKey=…',
///   lastRead: 'Never used',
///   onGetLink: controller.make,
///   onMakeNewLink: confirmAndMake,
///   onTurnOff: confirmAndTurnOff,
///   onCopy: (text) => copyToClipboard(context, text),
/// );
/// ```
class CalendarLinkPanel extends StatelessWidget {
  /// Creates the panel for a link that is on when [enabled].
  const CalendarLinkPanel({
    required this.onGetLink,
    required this.onMakeNewLink,
    required this.onTurnOff,
    required this.onCopy,
    this.enabled = false,
    this.url,
    this.lastRead,
    this.changed = false,
    this.isLoading = false,
    this.error,
    this.busy = false,
    this.copyUnavailableReason,
    super.key,
  });

  /// Whether the account has a link that works.
  final bool enabled;

  /// The link, only right after it was made; null otherwise.
  final String? url;

  /// When a calendar app last read the link, already worded: "Last read 2
  /// hours ago" or "Never used". Shown while [enabled].
  final String? lastRead;

  /// Whether the person's old link stopped working and this is the new one.
  final bool changed;

  /// Whether the link's state is still loading; shows a loader alone.
  final bool isLoading;

  /// Why the link's state could not load, worded for a person; shown alone.
  final String? error;

  /// Whether a make or turn-off is under way; the buttons wait for it.
  final bool busy;

  /// Why copying is unavailable on this platform, or null when it works.
  final String? copyUnavailableReason;

  /// Called by "Get the link" while there is none.
  final VoidCallback onGetLink;

  /// Called by "Make a new link". The caller replaces the link, which stops
  /// the old one at once.
  final VoidCallback onMakeNewLink;

  /// Called by "Turn off the link".
  final VoidCallback onTurnOff;

  /// Called with [url] by the copy button.
  final Future<void> Function(String text) onCopy;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final url = this.url;
    final error = this.error;
    final lastRead = this.lastRead;
    final secondary = TextStyle(
      fontSize: 13,
      color: tokens.secondaryForeground,
    );

    if (isLoading) return const Align(child: QuarkLoader(size: 20));
    if (error != null) {
      return Text(error, style: TextStyle(color: tokens.error));
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: tokens.spacingSm,
      children: [
        if (changed)
          Text(
            'Your calendar link changed. Copy the new one.',
            key: const ValueKey('calendar_link_changed'),
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: tokens.primary,
            ),
          ),
        if (url != null) ...[
          Row(
            children: [
              Expanded(child: SelectableText(url)),
              CopyButton(
                key: const ValueKey('calendar_link_copy'),
                text: url,
                onCopy: onCopy,
                unavailableReason: copyUnavailableReason,
              ),
            ],
          ),
          Text(
            'Copy it now. To keep it safe, Quark shows this link only once.',
            style: secondary,
          ),
        ] else if (enabled)
          const Text(
            'Your calendar link is on. To keep it safe, Quark showed it only '
            'once. To add your calendar to another app, make a new link and '
            'paste it into every app that used the old one.',
          )
        else
          const Text('You have no calendar link turned on.'),
        if (enabled && lastRead != null) Text(lastRead, style: secondary),
        Wrap(
          spacing: tokens.spacingSm,
          runSpacing: tokens.spacingXs,
          children: [
            if (enabled) ...[
              OutlinedButton(
                key: const ValueKey('calendar_link_new'),
                onPressed: busy ? null : onMakeNewLink,
                child: const Text('Make a new link'),
              ),
              TextButton(
                key: const ValueKey('calendar_link_turn_off'),
                onPressed: busy ? null : onTurnOff,
                child: const Text('Turn off the link'),
              ),
            ] else
              FilledButton(
                key: const ValueKey('calendar_link_get'),
                onPressed: busy ? null : onGetLink,
                child: const Text('Get the link'),
              ),
          ],
        ),
      ],
    );
  }
}
