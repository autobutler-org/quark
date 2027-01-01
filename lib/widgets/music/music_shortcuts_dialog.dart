import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One entry in the music keyboard shortcuts dialog (#6087).
class MusicShortcutEntry {
  /// Creates an entry with its key [caps], [spokenKeys] for screen readers,
  /// and plain-language [description].
  const MusicShortcutEntry({
    required this.caps,
    required this.spokenKeys,
    required this.description,
  });

  /// Individual key legends shown as key caps, joined with `+` when more than
  /// one key is held together.
  final List<String> caps;

  /// Screen-reader wording for [caps], such as `"Shift Left arrow"`.
  final String spokenKeys;

  /// What the shortcut does.
  final String description;
}

/// The in-app list of keyboard shortcuts for Music pages and the audio player
/// (#6087), opened with `?` or the full player's keyboard button.
///
/// Follows the active [QuarkTokens] theme so it reads cleanly in both light
/// and dark mode, and scrolls cleanly on small screens or large text scales.
///
/// Key prefixes: `music_shortcuts_dialog` on the dialog and
/// `music_shortcuts_close` on the Close button.
class MusicShortcutsDialog extends StatelessWidget {
  /// Creates the music keyboard shortcuts dialog.
  const MusicShortcutsDialog({super.key});

  /// Every shortcut handled by `MusicKeyboardShortcuts`.
  static const List<MusicShortcutEntry> shortcuts = [
    MusicShortcutEntry(
      caps: ['Space'],
      spokenKeys: 'Space',
      description: 'Play or pause',
    ),
    MusicShortcutEntry(
      caps: ['←'],
      spokenKeys: 'Left arrow',
      description: 'Back 10 seconds (15 s for long audio)',
    ),
    MusicShortcutEntry(
      caps: ['→'],
      spokenKeys: 'Right arrow',
      description: 'Forward 10 seconds (30 s for long audio)',
    ),
    MusicShortcutEntry(
      caps: ['Shift', '←'],
      spokenKeys: 'Shift Left arrow',
      description: 'Previous song',
    ),
    MusicShortcutEntry(
      caps: ['Shift', '→'],
      spokenKeys: 'Shift Right arrow',
      description: 'Next song',
    ),
    MusicShortcutEntry(
      caps: ['↑'],
      spokenKeys: 'Up arrow',
      description: 'Volume up 10%',
    ),
    MusicShortcutEntry(
      caps: ['↓'],
      spokenKeys: 'Down arrow',
      description: 'Volume down 10%',
    ),
    MusicShortcutEntry(
      caps: ['M'],
      spokenKeys: 'M',
      description: 'Mute or unmute',
    ),
    MusicShortcutEntry(
      caps: ['S'],
      spokenKeys: 'S',
      description: 'Shuffle on or off',
    ),
    MusicShortcutEntry(
      caps: ['R'],
      spokenKeys: 'R',
      description: 'Repeat: off, all, one',
    ),
    MusicShortcutEntry(
      caps: ['?'],
      spokenKeys: 'Question mark',
      description: 'Show this help',
    ),
  ];

  /// Shows the dialog above [context] and completes when it is dismissed.
  static Future<void> show(BuildContext context) => showDialog<void>(
    context: context,
    builder: (_) => const MusicShortcutsDialog(),
  );

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return AlertDialog(
      key: const ValueKey('music_shortcuts_dialog'),
      title: const Text('Keyboard shortcuts'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final entry in shortcuts)
                _MusicShortcutRow(entry: entry, tokens: tokens),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('music_shortcuts_close'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _MusicShortcutRow extends StatelessWidget {
  const _MusicShortcutRow({required this.entry, required this.tokens});

  final MusicShortcutEntry entry;
  final QuarkTokens tokens;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      label: '${entry.description}, ${entry.spokenKeys}',
      child: ExcludeSemantics(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 108,
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: tokens.spacingXs,
                  runSpacing: tokens.spacingXs,
                  children: [
                    for (final (i, cap) in entry.caps.indexed) ...[
                      if (i > 0)
                        Text(
                          '+',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: tokens.mutedForeground,
                          ),
                        ),
                      _KeyCap(label: cap, tokens: tokens),
                    ],
                  ],
                ),
              ),
              SizedBox(width: tokens.spacingMd),
              Expanded(
                child: Text(
                  entry.description,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KeyCap extends StatelessWidget {
  const _KeyCap({required this.label, required this.tokens});

  final String label;
  final QuarkTokens tokens;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 28),
    padding: EdgeInsets.symmetric(
      horizontal: tokens.spacingSm,
      vertical: tokens.spacingXs,
    ),
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: tokens.input,
      border: Border.all(color: tokens.border),
      borderRadius: BorderRadius.circular(tokens.radiusSm),
    ),
    child: Text(
      label,
      textAlign: TextAlign.center,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: tokens.foreground,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}
