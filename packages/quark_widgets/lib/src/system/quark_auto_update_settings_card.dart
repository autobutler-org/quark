import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/quark_dropdown_field.dart';
import '../core/quark_loader.dart';
import '../models/quark_update_status.dart';
import '../settings/settings_row.dart';
import '../theme/quark_tokens.dart';

/// Automatic update controls for Settings: an on/off switch and a local
/// quiet-time picker, or a plain-language notice when automatic updates are
/// managed outside Quark.
///
/// Data in, callbacks out: the caller owns the saved settings, quiet-hour
/// options, plain-language summary text, and any error sentence.
///
/// Key prefixes: `updates_settings_card`, `updates_unavailable_notice`,
/// `updates_auto_switch`, `updates_quiet_hour_picker`, `updates_time_zone_note`,
/// `updates_use_local_time`, `updates_settings_saving`, and `updates_settings_error`.
///
/// ```dart
/// QuarkAutoUpdateSettingsCard(
///   isAvailable: true,
///   enabled: true,
///   quietHour: 3,
///   scheduleSummary: 'Quark will install updates overnight around 3:00 AM.',
///   quietHourOptions: options,
///   onEnabledChanged: controller.setEnabled,
///   onQuietHourChanged: controller.setQuietHour,
/// );
/// ```
class QuarkAutoUpdateSettingsCard extends StatelessWidget {
  /// Creates an automatic-update settings card.
  const QuarkAutoUpdateSettingsCard({
    required this.isAvailable,
    required this.enabled,
    required this.quietHour,
    required this.scheduleSummary,
    required this.quietHourOptions,
    this.unavailableMessage,
    this.isSaving = false,
    this.error,
    this.onEnabledChanged,
    this.onQuietHourChanged,
    this.timeZoneNote,
    this.onUseLocalTime,
    super.key,
  });

  /// Whether automatic updates can be turned on and scheduled on this device.
  final bool isAvailable;

  /// Whether automatic updates are currently turned on.
  final bool enabled;

  /// Selected local quiet hour (0–23).
  final int quietHour;

  /// Plain-language schedule explanation shown under the switch.
  final String scheduleSummary;

  /// Choices offered in the Quiet time dropdown.
  final List<QuarkQuietHourOption> quietHourOptions;

  /// Plain-language explanation shown instead of controls when [isAvailable]
  /// is false.
  final String? unavailableMessage;

  /// Whether a settings change is currently being saved. Disables controls.
  final bool isSaving;

  /// Caller-composed error sentence for a failed save, or null.
  final String? error;

  /// Called when the admin toggles automatic updates. Null disables the switch.
  final ValueChanged<bool>? onEnabledChanged;

  /// Called with the newly chosen hour (0–23). Null disables the picker.
  final ValueChanged<int>? onQuietHourChanged;

  /// Explains that [quietHour] is not in the admin's own time, or null when it
  /// is. Shown with a button that calls [onUseLocalTime].
  final String? timeZoneNote;

  /// Called when the admin puts the quiet hour in their own time zone. Null
  /// disables the button.
  final VoidCallback? onUseLocalTime;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);

    if (!isAvailable) {
      return Card(
        key: const ValueKey('updates_settings_card'),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: Row(
            key: const ValueKey('updates_unavailable_notice'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                QuarkIcons.info_outline,
                size: 20,
                color: tokens.secondaryForeground,
              ),
              SizedBox(width: tokens.spacingSm),
              Expanded(
                child: Text(
                  unavailableMessage ??
                      "Automatic updates aren't available on this device.",
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.cardForeground,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final pickerEnabled = enabled && !isSaving && onQuietHourChanged != null;

    return Card(
      key: const ValueKey('updates_settings_card'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacingMd),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsRow.toggle(
              key: const ValueKey('updates_auto_switch'),
              title: const Text('Automatic updates'),
              subtitle: Text(scheduleSummary),
              value: enabled,
              onChanged: isSaving ? null : onEnabledChanged,
            ),
            SizedBox(height: tokens.spacingMd),
            QuarkDropdownField<int>(
              key: const ValueKey('updates_quiet_hour_picker'),
              labelText: 'Quiet time',
              initialValue: quietHour,
              items: [
                for (final option in quietHourOptions)
                  DropdownMenuItem<int>(
                    value: option.hour,
                    child: Text(option.label, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: pickerEnabled
                  ? (hour) {
                      if (hour != null) onQuietHourChanged!(hour);
                    }
                  : null,
            ),
            if (timeZoneNote != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                timeZoneNote!,
                key: const ValueKey('updates_time_zone_note'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.cardForeground,
                ),
              ),
              TextButton(
                key: const ValueKey('updates_use_local_time'),
                onPressed: isSaving ? null : onUseLocalTime,
                child: const Text('Use my time zone'),
              ),
            ],
            if (enabled) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                'Pauses during uploads or backups.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.secondaryForeground,
                ),
              ),
            ],
            if (isSaving) ...[
              SizedBox(height: tokens.spacingSm),
              Row(
                key: const ValueKey('updates_settings_saving'),
                children: [
                  const QuarkLoader(size: 16),
                  SizedBox(width: tokens.spacingSm),
                  Text(
                    'Saving…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: tokens.secondaryForeground,
                    ),
                  ),
                ],
              ),
            ],
            if (error != null) ...[
              SizedBox(height: tokens.spacingSm),
              Text(
                error!,
                key: const ValueKey('updates_settings_error'),
                style: theme.textTheme.bodySmall?.copyWith(color: tokens.error),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
