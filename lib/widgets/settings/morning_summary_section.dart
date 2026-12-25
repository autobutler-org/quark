import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Settings section for the morning summary (#4852): reads and drives
/// [MorningSummaryController], opens the time picker, and words the note
/// when the phone does not allow the app's alerts.
///
/// App-coupled: the controller schedules the phone's alerts. Shown on iOS
/// and Android while signed in.
///
/// ```dart
/// if (MorningSummaryController.instance.isSupported)
///   const MorningSummarySection()
/// ```
class MorningSummarySection extends StatefulWidget {
  /// Creates the section. A test passes its own [controller].
  const MorningSummarySection({
    this.controller,
    this.showPermissionStatus = true,
    this.embedded = false,
    super.key,
  });

  /// The summary; [MorningSummaryController.instance] when null.
  final MorningSummaryController? controller;

  /// Whether to show the per-section blocked note under the switch. False when
  /// a shared [PhoneAlertsPermissionBannerSection] sits above it.
  final bool showPermissionStatus;

  /// Whether to render directly inside a parent [QuarkSection].
  final bool embedded;

  @override
  State<MorningSummarySection> createState() => MorningSummarySectionState();
}

/// The state of [MorningSummarySection]: loads the stored settings once.
class MorningSummarySectionState extends State<MorningSummarySection> {
  late final MorningSummaryController _controller =
      widget.controller ?? MorningSummaryController.instance;

  /// What the section says when the phone does not allow the app's alerts.
  static const String blockedNote =
      "Alerts are off for Quark on this phone. To get the summary, open the "
      "phone's Settings, find Quark, and allow notifications.";

  @override
  void initState() {
    super.initState();
    unawaited(_controller.load());
  }

  Future<void> _pickTime() async {
    final minute = _controller.minuteOfDay;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
    );
    if (picked == null || !mounted) return;
    await _controller.setMinuteOfDay(picked.hour * 60 + picked.minute);
  }

  @override
  Widget build(BuildContext context) {
    final use24Hour = MediaQuery.alwaysUse24HourFormatOf(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final minute = c.minuteOfDay;
        final busy = !c.hasLoaded || c.isSaving;
        return MorningSummarySetting(
          enabled: c.enabled,
          embedded: widget.embedded,
          timeLabel: CalendarLabels.time(
            DateTime(2000, 1, 1, minute ~/ 60, minute % 60),
            use24Hour: use24Hour,
          ),
          onChanged: busy ? null : c.setEnabled,
          onPickTime: busy ? null : _pickTime,
          note: widget.showPermissionStatus && c.alertsBlocked
              ? blockedNote
              : null,
        );
      },
    );
  }
}
