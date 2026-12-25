import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the **Remind me** picker sheet (#5500) and resolves with the chosen
/// future timestamp, or `null` if dismissed.
Future<DateTime?> showChatRemindMeSheet(
  BuildContext context, {
  DateTime Function() now = DateTime.now,
}) => showQuarkSheet<DateTime>(
  context,
  title: 'Remind me',
  builder: (sheetContext) => QuarkChatScheduleSheet(
    now: now,
    subtitle:
        'Stays on this device. No message text leaves your device or shows on '
        'a lock screen.',
    presets: QuarkChatScheduleSheet.reminderPresets(now()),
    confirmLabel: 'Set reminder',
    onSelect: (when) => Navigator.of(sheetContext).pop(when),
  ),
);
