import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the **Deliver later** picker sheet (#5499) and resolves with the
/// chosen future timestamp, or `null` if dismissed.
Future<DateTime?> showChatDeliverLaterSheet(
  BuildContext context, {
  DateTime Function() now = DateTime.now,
}) => showQuarkSheet<DateTime>(
  context,
  title: 'Deliver later',
  builder: (sheetContext) => QuarkChatScheduleSheet(
    now: now,
    subtitle:
        'Stays on this device until it sends. Your Quark never sees it early.',
    presets: QuarkChatScheduleSheet.deliverLaterPresets(now()),
    confirmLabel: 'Schedule',
    onSelect: (when) => Navigator.of(sheetContext).pop(when),
  ),
);
