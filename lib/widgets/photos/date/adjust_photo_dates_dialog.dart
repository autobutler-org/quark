import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_date.dart';
import 'package:quark/utils/photo_dates.dart';
import 'package:quark/widgets/photos/date/photo_date_time_fields.dart';
import 'package:quark/widgets/photos/date/photo_offset_dropdown.dart';
import 'package:quark/widgets/photos/date/photo_shift_fields.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The ways Adjust date changes a selection.
enum AdjustDatesMode { shift, zone, set }

/// Adjust date for a selection of [count] photos (#4174), one of three ways:
///
/// - **Shift** moves every date by an amount and keeps the gaps between them:
///   a camera clock an hour off.
/// - **Time zone** says where the photos were taken: a camera left on home
///   time during a trip. The moment stays; the clock shown moves.
/// - **Set one date** gives them all one date, a second apart so they keep
///   their order: a box of scanned prints.
///
/// The apply button says what it does to how many photos, which is the
/// confirmation. Pops with the [PhotoDateAction], or null when canceled.
///
/// Keys: `adjust_dates_mode_shift`, `adjust_dates_mode_zone`,
/// `adjust_dates_mode_set`, `adjust_dates_apply`, `adjust_dates_cancel`,
/// `adjust_dates_zone`, and [PhotoShiftFields]' and [PhotoDateTimeFields]'.
class AdjustPhotoDatesDialog extends StatefulWidget {
  /// Creates the dialog for [count] photos.
  const AdjustPhotoDatesDialog({required this.count, super.key});

  /// Shows the dialog and answers with the change chosen.
  static Future<PhotoDateAction?> show(
    BuildContext context, {
    required int count,
  }) => showDialog<PhotoDateAction>(
    context: context,
    builder: (_) => AdjustPhotoDatesDialog(count: count),
  );

  /// How many photos are selected.
  final int count;

  @override
  State<AdjustPhotoDatesDialog> createState() => _AdjustPhotoDatesDialogState();
}

class _AdjustPhotoDatesDialogState extends State<AdjustPhotoDatesDialog> {
  AdjustDatesMode _mode = AdjustDatesMode.shift;
  final _amount = TextEditingController(text: '1');
  PhotoShiftUnit _unit = PhotoShiftUnit.hours;
  bool _later = true;
  late int _offset = PhotoDates.deviceOffset(DateTime.now());
  late DateTime _wallClock = () {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day, 12);
  }();

  @override
  void initState() {
    super.initState();
    _amount.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  /// The change chosen, or null while the shift is zero.
  PhotoDateAction? get _action => switch (_mode) {
    AdjustDatesMode.shift => switch (int.tryParse(_amount.text) ?? 0) {
      0 => null,
      final n => PhotoDateAction.shift(_unit.size * (_later ? n : -n)),
    },
    AdjustDatesMode.zone => PhotoDateAction.zone(_offset),
    AdjustDatesMode.set => PhotoDateAction.set(_wallClock, _offset),
  };

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final photos = widget.count == 1 ? '1 photo' : '${widget.count} photos';
    final action = _action;
    return AlertDialog(
      title: const Text('Adjust date'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Chips wrap on a phone, where three segments do not fit.
            Wrap(
              spacing: tokens.spacingSm,
              runSpacing: tokens.spacingSm,
              children: [
                for (final (mode, label) in const [
                  (AdjustDatesMode.shift, 'Shift'),
                  (AdjustDatesMode.zone, 'Time zone'),
                  (AdjustDatesMode.set, 'Set one date'),
                ])
                  ChoiceChip(
                    mouseCursor: WidgetStateMouseCursor.clickable,
                    key: ValueKey('adjust_dates_mode_${mode.name}'),
                    label: Text(label),
                    selected: _mode == mode,
                    onSelected: (_) => setState(() => _mode = mode),
                  ),
              ],
            ),
            SizedBox(height: tokens.spacingMd),
            Text(switch (_mode) {
              AdjustDatesMode.shift =>
                'Moves every date by the same amount, so the gaps between '
                    'photos stay as they were.',
              AdjustDatesMode.zone =>
                'Where these photos were taken. The moment stays; the time '
                    'shown follows the zone.',
              AdjustDatesMode.set =>
                'Gives every photo this date, a second apart so they keep '
                    'their order.',
            }, style: Theme.of(context).textTheme.bodySmall),
            SizedBox(height: tokens.spacingMd),
            switch (_mode) {
              AdjustDatesMode.shift => PhotoShiftFields(
                amount: _amount,
                unit: _unit,
                later: _later,
                onUnitChanged: (v) => setState(() => _unit = v),
                onLaterChanged: (v) => setState(() => _later = v),
              ),
              AdjustDatesMode.zone => PhotoOffsetDropdown(
                key: const ValueKey('adjust_dates_zone'),
                label: 'Taken in',
                value: _offset,
                onChanged: (v) => setState(() => _offset = v),
              ),
              AdjustDatesMode.set => PhotoDateTimeFields(
                wallClock: _wallClock,
                offsetMinutes: _offset,
                onWallClockChanged: (v) => setState(() => _wallClock = v),
                onOffsetChanged: (v) => setState(() => _offset = v),
              ),
            },
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('adjust_dates_cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('adjust_dates_apply'),
          onPressed: action == null
              ? null
              : () => Navigator.of(context).pop(action),
          child: Text(switch (_mode) {
            AdjustDatesMode.shift => 'Shift $photos',
            AdjustDatesMode.zone => 'Set the zone of $photos',
            AdjustDatesMode.set => 'Set the date of $photos',
          }),
        ),
      ],
    );
  }
}
