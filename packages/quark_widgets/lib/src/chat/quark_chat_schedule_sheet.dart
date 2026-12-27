import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/chat_schedule_preset.dart';
import '../theme/quark_tokens.dart';

/// Picks a future time on this device — to deliver a chat message later
/// (#5499) or to come back to a message as a private reminder (#5500).
///
/// Offers plain-language household presets ([presets], built relative to [now]
/// via [deliverLaterPresets] or [reminderPresets]) plus **Pick date and time…**
/// for choosing any future date and clock time. Past times are rejected cleanly
/// with [pastTimeError] so a scheduled send or reminder is never born overdue.
///
/// Every preset row, the custom toggle, the date and time pickers, and the
/// confirm button meet the 48dp minimum touch target, and clock figures use
/// tabular numerals so times align cleanly down the sheet.
///
/// Key prefixes: `chat_schedule_subtitle` on the optional privacy note,
/// `chat_schedule_preset_<id>` on each preset row,
/// `chat_schedule_custom_toggle` on **Pick date and time…**,
/// `chat_schedule_custom_date` and `chat_schedule_custom_time` on the custom
/// date and time buttons, `chat_schedule_error` on the past-time message, and
/// `chat_schedule_custom_submit` on the confirm button.
///
/// ```dart
/// QuarkChatScheduleSheet(
///   presets: QuarkChatScheduleSheet.deliverLaterPresets(DateTime.now()),
///   subtitle: 'Stays on this device until it sends.',
///   onSelect: (when) {},
/// );
/// ```
class QuarkChatScheduleSheet extends StatefulWidget {
  /// Creates a schedule picker sheet body.
  const QuarkChatScheduleSheet({
    required this.presets,
    required this.onSelect,
    this.now = DateTime.now,
    this.subtitle,
    this.confirmLabel = 'Schedule',
    this.initialCustomAt,
    this.pickDate,
    this.pickTime,
    super.key,
  });

  /// Quick future choices offered above **Pick date and time…**.
  final List<ChatSchedulePreset> presets;

  /// Called once with the chosen future timestamp.
  final ValueChanged<DateTime> onSelect;

  /// Clock used to validate that a chosen time is still in the future.
  final DateTime Function() now;

  /// Optional plain-language note shown above the presets (for example noting
  /// that the draft or reminder stays on this device).
  final String? subtitle;

  /// Label on the custom date-and-time submit button (for example `"Schedule"`
  /// or `"Set reminder"`).
  final String confirmLabel;

  /// Initial date and time pre-filled when **Pick date and time…** opens.
  /// Defaults to one hour after [now], rounded up to the next 5 minutes.
  final DateTime? initialCustomAt;

  /// Optional date-picker override for tests; defaults to [showDatePicker].
  final Future<DateTime?> Function(BuildContext context, DateTime initial)?
  pickDate;

  /// Optional time-picker override for tests; defaults to [showTimePicker].
  final Future<TimeOfDay?> Function(BuildContext context, TimeOfDay initial)?
  pickTime;

  /// Plain-language message shown when a chosen date and time is not in the
  /// future.
  static const String pastTimeError = 'Pick a time in the future.';

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  /// Formats [at] as 24-hour `HH:mm`.
  static String formatClock(DateTime at) =>
      '${at.hour.toString().padLeft(2, '0')}:'
      '${at.minute.toString().padLeft(2, '0')}';

  /// Formats [at]'s calendar day relative to [now] (`"Today"`, `"Tomorrow"`,
  /// or `"Mon, Dec 28"`).
  static String formatDay(DateTime at, {required DateTime now}) {
    final today = DateTime(now.year, now.month, now.day);
    final targetDay = DateTime(at.year, at.month, at.day);
    final diffDays = targetDay.difference(today).inDays;
    if (diffDays == 0) return 'Today';
    if (diffDays == 1) return 'Tomorrow';
    final weekday = _weekdays[at.weekday - 1];
    final month = _months[at.month - 1];
    final yearSuffix = at.year == now.year ? '' : ' ${at.year}';
    return '$weekday, $month ${at.day}$yearSuffix';
  }

  /// Formats [at] relative to [now] for status lines such as
  /// `"Scheduled for 20:00"` or `"Scheduled for tomorrow, 08:00"`.
  static String formatTarget(DateTime at, {required DateTime now}) {
    final clock = formatClock(at);
    final today = DateTime(now.year, now.month, now.day);
    final targetDay = DateTime(at.year, at.month, at.day);
    final diffDays = targetDay.difference(today).inDays;
    if (diffDays == 0) return clock;
    if (diffDays == 1) return 'tomorrow, $clock';
    return '${formatDay(at, now: now)}, $clock';
  }

  /// Household presets for **Deliver later** (#5499) relative to [now]:
  /// **In 1 hour**, **Tonight at 20:00** (when before 20:00), and
  /// **Tomorrow morning at 08:00**.
  static List<ChatSchedulePreset> deliverLaterPresets(DateTime now) {
    final inOneHour = _stripSubMinute(now.add(const Duration(hours: 1)));
    final tonight = DateTime(now.year, now.month, now.day, 20);
    final tomorrowMorning = DateTime(now.year, now.month, now.day + 1, 8);
    return [
      ChatSchedulePreset(
        id: 'in_1_hour',
        label: 'In 1 hour',
        timeLabel: formatClock(inOneHour),
        at: inOneHour,
      ),
      if (tonight.isAfter(now))
        ChatSchedulePreset(
          id: 'tonight',
          label: 'Tonight at 20:00',
          timeLabel: 'Today',
          at: tonight,
        ),
      ChatSchedulePreset(
        id: 'tomorrow_morning',
        label: 'Tomorrow morning at 08:00',
        timeLabel: 'Tomorrow',
        at: tomorrowMorning,
      ),
    ];
  }

  /// Household presets for **Remind me…** (#5500) relative to [now]:
  /// **In 30 minutes**, **In 2 hours**, **Tonight at 20:00** (when before
  /// 20:00), and **Tomorrow morning at 08:00**.
  static List<ChatSchedulePreset> reminderPresets(DateTime now) {
    final in30Min = _stripSubMinute(now.add(const Duration(minutes: 30)));
    final in2Hours = _stripSubMinute(now.add(const Duration(hours: 2)));
    final tonight = DateTime(now.year, now.month, now.day, 20);
    final tomorrowMorning = DateTime(now.year, now.month, now.day + 1, 8);
    return [
      ChatSchedulePreset(
        id: 'in_30_minutes',
        label: 'In 30 minutes',
        timeLabel: formatClock(in30Min),
        at: in30Min,
      ),
      ChatSchedulePreset(
        id: 'in_2_hours',
        label: 'In 2 hours',
        timeLabel: formatClock(in2Hours),
        at: in2Hours,
      ),
      if (tonight.isAfter(now))
        ChatSchedulePreset(
          id: 'tonight',
          label: 'Tonight at 20:00',
          timeLabel: 'Today',
          at: tonight,
        ),
      ChatSchedulePreset(
        id: 'tomorrow_morning',
        label: 'Tomorrow morning at 08:00',
        timeLabel: 'Tomorrow',
        at: tomorrowMorning,
      ),
    ];
  }

  static DateTime _stripSubMinute(DateTime dt) =>
      DateTime(dt.year, dt.month, dt.day, dt.hour, dt.minute);

  static DateTime _defaultCustom(DateTime now) {
    final base = now.add(const Duration(hours: 1));
    final remainder = base.minute % 5;
    final rounded = remainder == 0
        ? base
        : base.add(Duration(minutes: 5 - remainder));
    return DateTime(
      rounded.year,
      rounded.month,
      rounded.day,
      rounded.hour,
      rounded.minute,
    );
  }

  @override
  State<QuarkChatScheduleSheet> createState() => _QuarkChatScheduleSheetState();
}

class _QuarkChatScheduleSheetState extends State<QuarkChatScheduleSheet> {
  bool _customOpen = false;
  late DateTime _customAt =
      widget.initialCustomAt ??
      QuarkChatScheduleSheet._defaultCustom(widget.now());
  bool _showPastError = false;

  void _selectTime(DateTime target) {
    if (!target.isAfter(widget.now())) {
      setState(() => _showPastError = true);
      return;
    }
    setState(() => _showPastError = false);
    widget.onSelect(target);
  }

  Future<void> _handlePickDate() async {
    final currentNow = widget.now();
    final firstDate = DateTime(
      currentNow.year,
      currentNow.month,
      currentNow.day,
    );
    final initial = _customAt.isBefore(firstDate) ? firstDate : _customAt;
    final picked = widget.pickDate != null
        ? await widget.pickDate!(context, initial)
        : await showDatePicker(
            context: context,
            initialDate: initial,
            firstDate: firstDate,
            lastDate: DateTime(currentNow.year + 2, 12, 31),
          );
    if (picked == null || !mounted) return;
    final next = DateTime(
      picked.year,
      picked.month,
      picked.day,
      _customAt.hour,
      _customAt.minute,
    );
    setState(() {
      _customAt = next;
      _showPastError = !next.isAfter(widget.now());
    });
  }

  Future<void> _handlePickTime() async {
    final initial = TimeOfDay.fromDateTime(_customAt);
    final picked = widget.pickTime != null
        ? await widget.pickTime!(context, initial)
        : await showTimePicker(context: context, initialTime: initial);
    if (picked == null || !mounted) return;
    final next = DateTime(
      _customAt.year,
      _customAt.month,
      _customAt.day,
      picked.hour,
      picked.minute,
    );
    setState(() {
      _customAt = next;
      _showPastError = !next.isAfter(widget.now());
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final currentNow = widget.now();
    final isCustomPast = !_customAt.isAfter(currentNow);
    final showError = _showPastError || (_customOpen && isCustomPast);
    final tabular = const [FontFeature.tabularFigures()];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.subtitle case final subtitle? when subtitle.isNotEmpty) ...[
          Text(
            subtitle,
            key: const ValueKey('chat_schedule_subtitle'),
            style: TextStyle(fontSize: 13, color: tokens.mutedForeground),
          ),
          SizedBox(height: tokens.spacingSm),
        ],
        for (final preset in widget.presets)
          InkWell(
            mouseCursor: WidgetStateMouseCursor.clickable,
            key: ValueKey('chat_schedule_preset_${preset.id}'),
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            onTap: () => _selectTime(preset.at),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: kMinInteractiveDimension,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacingSm,
                  vertical: tokens.spacingSm,
                ),
                child: Row(
                  children: [
                    Icon(
                      QuarkIcons.schedule_rounded,
                      size: 18,
                      color: tokens.mutedForeground,
                    ),
                    SizedBox(width: tokens.spacingSm),
                    Expanded(
                      child: Text(
                        preset.label,
                        style: TextStyle(
                          color: tokens.foreground,
                          fontFeatures: tabular,
                        ),
                      ),
                    ),
                    if (preset.timeLabel.isNotEmpty) ...[
                      SizedBox(width: tokens.spacingSm),
                      Text(
                        preset.timeLabel,
                        style: TextStyle(
                          fontSize: 13,
                          color: tokens.mutedForeground,
                          fontFeatures: tabular,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
          child: Divider(height: 1, color: tokens.border),
        ),
        InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: const ValueKey('chat_schedule_custom_toggle'),
          borderRadius: BorderRadius.circular(tokens.radiusMd),
          onTap: () => setState(() {
            _customOpen = !_customOpen;
            if (_customOpen) {
              _showPastError = !_customAt.isAfter(widget.now());
            }
          }),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: kMinInteractiveDimension,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacingSm,
                vertical: tokens.spacingSm,
              ),
              child: Row(
                children: [
                  Icon(
                    QuarkIcons.calendar_today_outlined,
                    size: 18,
                    color: tokens.mutedForeground,
                  ),
                  SizedBox(width: tokens.spacingSm),
                  Expanded(
                    child: Text(
                      'Pick date and time…',
                      style: TextStyle(color: tokens.foreground),
                    ),
                  ),
                  Icon(
                    _customOpen
                        ? QuarkIcons.expand_less
                        : QuarkIcons.expand_more,
                    size: 18,
                    color: tokens.mutedForeground,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_customOpen) ...[
          SizedBox(height: tokens.spacingSm),
          OutlinedButton.icon(
            key: const ValueKey('chat_schedule_custom_date'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(kMinInteractiveDimension),
              alignment: AlignmentDirectional.centerStart,
            ),
            onPressed: _handlePickDate,
            icon: const Icon(QuarkIcons.calendar_today_outlined, size: 18),
            label: Text(
              QuarkChatScheduleSheet.formatDay(_customAt, now: currentNow),
              style: TextStyle(fontFeatures: tabular),
            ),
          ),
          SizedBox(height: tokens.spacingSm),
          OutlinedButton.icon(
            key: const ValueKey('chat_schedule_custom_time'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(kMinInteractiveDimension),
              alignment: AlignmentDirectional.centerStart,
            ),
            onPressed: _handlePickTime,
            icon: const Icon(QuarkIcons.schedule_rounded, size: 18),
            label: Text(
              QuarkChatScheduleSheet.formatClock(_customAt),
              style: TextStyle(fontFeatures: tabular),
            ),
          ),
          if (showError) ...[
            SizedBox(height: tokens.spacingSm),
            Text(
              QuarkChatScheduleSheet.pastTimeError,
              key: const ValueKey('chat_schedule_error'),
              style: TextStyle(fontSize: 13, color: tokens.error),
            ),
          ],
          SizedBox(height: tokens.spacingMd),
          FilledButton(
            key: const ValueKey('chat_schedule_custom_submit'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(kMinInteractiveDimension),
            ),
            onPressed: isCustomPast ? null : () => _selectTime(_customAt),
            child: Text(widget.confirmLabel),
          ),
        ] else if (showError) ...[
          SizedBox(height: tokens.spacingSm),
          Text(
            QuarkChatScheduleSheet.pastTimeError,
            key: const ValueKey('chat_schedule_error'),
            style: TextStyle(fontSize: 13, color: tokens.error),
          ),
        ],
      ],
    );
  }
}
