import 'package:material_ui/material_ui.dart';
import 'package:quark/models/photo_date.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/utils/photo_dates.dart';
import 'package:quark/widgets/photos/date/photo_date_time_fields.dart';

/// Edit date and time for one photo (#4174): a date, a time and a time zone,
/// with Save, Cancel and, for a photo already corrected, Revert to original.
///
/// It starts from the date in use on the clock where the photo was taken,
/// or from [fallback] in this device's zone for a photo with no date. Pops
/// with a set or revert [PhotoDateAction], or null when canceled.
///
/// Keys: `photo_date_dialog_save`, `photo_date_dialog_revert`,
/// `photo_date_dialog_cancel`, and [PhotoDateTimeFields]'.
class PhotoDateEditDialog extends StatefulWidget {
  /// Creates the dialog for a photo whose date is [date].
  const PhotoDateEditDialog({
    required this.date,
    required this.fallback,
    super.key,
  });

  /// Shows the dialog and answers with the change chosen.
  static Future<PhotoDateAction?> show(
    BuildContext context, {
    required PhotoTakenDate? date,
    required DateTime fallback,
  }) => showDialog<PhotoDateAction>(
    context: context,
    builder: (_) => PhotoDateEditDialog(date: date, fallback: fallback),
  );

  /// The photo's date now, null when it has none.
  final PhotoTakenDate? date;

  /// Where the fields start for a photo with no date: its file's date.
  final DateTime fallback;

  @override
  State<PhotoDateEditDialog> createState() => _PhotoDateEditDialogState();
}

class _PhotoDateEditDialogState extends State<PhotoDateEditDialog> {
  late DateTime _wallClock;
  late int _offset;

  @override
  void initState() {
    super.initState();
    final current = widget.date?.current;
    final at = current?.takenAt ?? widget.fallback;
    _offset = current?.offsetMinutes ?? PhotoDates.deviceOffset(at);
    _wallClock = PhotoDates.wallClock(at, _offset);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit date and time'),
      content: SingleChildScrollView(
        child: PhotoDateTimeFields(
          wallClock: _wallClock,
          offsetMinutes: _offset,
          onWallClockChanged: (v) => setState(() => _wallClock = v),
          onOffsetChanged: (v) => setState(() => _offset = v),
        ),
      ),
      actions: [
        if (widget.date?.edited ?? false)
          TextButton(
            key: const ValueKey('photo_date_dialog_revert'),
            onPressed: () =>
                Navigator.of(context).pop(const PhotoDateAction.revert()),
            child: const Text('Revert to original'),
          ),
        TextButton(
          key: const ValueKey('photo_date_dialog_cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('photo_date_dialog_save'),
          onPressed: () => Navigator.of(
            context,
          ).pop(PhotoDateAction.set(_wallClock, _offset)),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
