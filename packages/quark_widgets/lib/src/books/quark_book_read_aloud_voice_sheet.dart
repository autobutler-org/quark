import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/read_aloud_voice_item.dart';
import '../theme/quark_tokens.dart';

/// Bottom-sheet content for choosing an on-device Read Aloud voice (#4912).
///
/// Displays plain voice names with a checkmark on [selectedVoiceId], a
/// **Play sample** button beside each row, an optional **Show all languages**
/// switch, and an optional plain-language [systemVoiceTip] explaining where to
/// install free system voices on this device.
///
/// Data flows in and callbacks flow out; nothing fetches or invokes platform
/// speech directly. Every tappable control clears the 48dp touch guideline.
///
/// Key prefixes: `book_read_aloud_voice_sheet` on the sheet surface,
/// `book_read_aloud_voice_close` on the close button,
/// `book_read_aloud_voice_show_all` on the all-languages toggle,
/// `book_read_aloud_voice_row_<id>` on each voice row, and
/// `book_read_aloud_voice_sample_<id>` on each row's sample button.
///
/// ```dart
/// QuarkBookReadAloudVoiceSheet(
///   voices: items,
///   selectedVoiceId: selectedId,
///   showAllLanguages: false,
///   onSelectVoice: controller.selectVoiceById,
///   onPlaySample: controller.playSampleById,
///   onShowAllLanguagesChanged: controller.setShowAllLanguages,
///   onClose: () => Navigator.of(context).pop(),
/// );
/// ```
class QuarkBookReadAloudVoiceSheet extends StatelessWidget {
  /// Creates a voice picker sheet listing [voices].
  const QuarkBookReadAloudVoiceSheet({
    required this.voices,
    required this.onSelectVoice,
    required this.onClose,
    this.selectedVoiceId,
    this.samplingVoiceId,
    this.onPlaySample,
    this.showAllLanguages = false,
    this.onShowAllLanguagesChanged,
    this.emptyMessage,
    this.systemVoiceTip,
    super.key,
  });

  /// Minimum touch target size clearing the 48dp guideline.
  static const double minTargetSize = 48;

  /// On-device voices to list.
  final List<ReadAloudVoiceItem> voices;

  /// Id of the currently chosen voice, or null.
  final String? selectedVoiceId;

  /// Id of the voice currently playing a sample, or null.
  final String? samplingVoiceId;

  /// Called with the chosen voice's id.
  final ValueChanged<String> onSelectVoice;

  /// Called when the reader taps Play sample beside a voice; null hides the
  /// sample button.
  final ValueChanged<String>? onPlaySample;

  /// Whether voices for every installed language are shown.
  final bool showAllLanguages;

  /// Called when the reader toggles **Show all languages**; null hides the
  /// toggle.
  final ValueChanged<bool>? onShowAllLanguagesChanged;

  /// Called when the reader taps Close.
  final VoidCallback onClose;

  /// Plain-language copy rendered when [voices] is empty.
  final String? emptyMessage;

  /// Optional plain-language tip about installing free system voices.
  final String? systemVoiceTip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final toggleAll = onShowAllLanguagesChanged;
    final sampleHandler = onPlaySample;
    final tip = systemVoiceTip;

    return Material(
      key: const ValueKey('book_read_aloud_voice_sheet'),
      color: tokens.card,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                tokens.spacingMd,
                tokens.spacingSm,
                tokens.spacingXs,
                tokens.spacingXs,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Voice',
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: tokens.foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('book_read_aloud_voice_close'),
                    tooltip: 'Close',
                    icon: const Icon(QuarkIcons.close),
                    color: tokens.secondaryForeground,
                    style: const ButtonStyle(
                      minimumSize: WidgetStatePropertyAll(
                        Size.square(minTargetSize),
                      ),
                    ),
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
            if (toggleAll != null)
              SwitchListTile(
                key: const ValueKey('book_read_aloud_voice_show_all'),
                title: Text(
                  'Show all languages',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.foreground,
                  ),
                ),
                value: showAllLanguages,
                onChanged: toggleAll,
              ),
            Divider(height: 1, color: tokens.border),
            if (voices.isEmpty)
              Padding(
                padding: EdgeInsets.all(tokens.spacingLg),
                child: Text(
                  emptyMessage ?? 'No offline voices available on this device.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: voices.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: tokens.border),
                  itemBuilder: (context, index) {
                    final voice = voices[index];
                    final selected = voice.id == selectedVoiceId;
                    final sampling = voice.id == samplingVoiceId;
                    final subtitle =
                        voice.detail != null && voice.detail!.isNotEmpty
                        ? '${voice.locale} · ${voice.detail}'
                        : voice.locale;
                    return ListTile(
                      key: ValueKey('book_read_aloud_voice_row_${voice.id}'),
                      minTileHeight: minTargetSize,
                      leading: Icon(
                        selected ? QuarkIcons.check : QuarkIcons.volume_up,
                        color: selected
                            ? tokens.primary
                            : tokens.mutedForeground,
                      ),
                      title: Text(
                        voice.name,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: tokens.foreground,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                      subtitle: subtitle.isEmpty
                          ? null
                          : Text(
                              subtitle,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: tokens.mutedForeground,
                              ),
                            ),
                      trailing: sampleHandler == null
                          ? null
                          : IconButton(
                              key: ValueKey(
                                'book_read_aloud_voice_sample_${voice.id}',
                              ),
                              tooltip: sampling ? 'Stop sample' : 'Play sample',
                              icon: Icon(
                                sampling
                                    ? QuarkIcons.stop
                                    : QuarkIcons.play_arrow,
                              ),
                              color: tokens.primary,
                              style: const ButtonStyle(
                                minimumSize: WidgetStatePropertyAll(
                                  Size.square(minTargetSize),
                                ),
                              ),
                              onPressed: () => sampleHandler(voice.id),
                            ),
                      onTap: () => onSelectVoice(voice.id),
                    );
                  },
                ),
              ),
            if (tip != null && tip.isNotEmpty) ...[
              Divider(height: 1, color: tokens.border),
              Padding(
                padding: EdgeInsets.all(tokens.spacingMd),
                child: Text(
                  tip,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
