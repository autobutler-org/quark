import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/photos/open_taken_span_photo.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark/widgets/users/user_avatar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Wires `CalendarEventDetails` to the app's delete confirmation, error copy,
/// household avatars, and optional past-event photos (#4823, #4830).
///
/// Delete asks with the same confirmation dialog as `CalendarEventEditorHost`.
/// On a successful delete, [onClose] closes the sheet or dialog; on failure,
/// the view stays open showing the error sentence from [Errors].
class CalendarEventDetailsHost extends StatefulWidget {
  /// Creates the details host for [event] and its tapped [occurrence].
  const CalendarEventDetailsHost({
    required this.event,
    required this.occurrence,
    required this.today,
    required this.delete,
    this.deleteOccurrence,
    required this.onEdit,
    required this.onCopy,
    required this.onClose,
    required this.onOpenPlace,
    required this.onOpenLink,
    required this.onCallPhone,
    this.people = const [],
    this.showPeople = true,
    this.photos,
    this.ownsPhotos = false,
    this.onSeeAllPhotos,
    super.key,
  });

  /// The stored event being read.
  final CalendarEvent event;

  /// The occurrence that was tapped.
  final CalendarEventItem occurrence;

  /// Today's date, for relative labels like "Today" and "Tomorrow".
  final DateTime today;

  /// Deletes the stored event by id.
  final Future<void> Function(int id) delete;

  /// Deletes [occurrence] with [scope] for a repeating event (#4818).
  final Future<void> Function(
    CalendarEventItem occurrence,
    CalendarSeriesScope scope,
  )?
  deleteOccurrence;

  /// Called when Edit is pressed.
  final VoidCallback onEdit;

  /// Called when Copy is pressed.
  final VoidCallback onCopy;

  /// Called when Close is pressed or after a delete succeeds.
  final VoidCallback onClose;

  /// Opens the event's place in the device's maps app.
  final ValueChanged<String> onOpenPlace;

  /// Opens a web link tapped in the event's notes.
  final ValueChanged<Uri> onOpenLink;

  /// Dials a phone number tapped in the event's notes.
  final ValueChanged<String> onCallPhone;

  /// Household accounts, used to draw profile pictures beside names.
  final List<CalendarPerson> people;

  /// Whether to show who the event is for.
  final bool showPeople;

  /// Photos taken during this occurrence, or null for an upcoming event.
  final TakenSpanController? photos;

  /// Whether this host owns [photos] and should dispose it on unmount.
  final bool ownsPhotos;

  /// Opens every photo taken during this occurrence in Photos.
  final VoidCallback? onSeeAllPhotos;

  @override
  State<CalendarEventDetailsHost> createState() =>
      _CalendarEventDetailsHostState();
}

class _CalendarEventDetailsHostState extends State<CalendarEventDetailsHost> {
  bool _isDeleting = false;
  String? _deleteError;

  @override
  void dispose() {
    if (widget.ownsPhotos) widget.photos?.dispose();
    super.dispose();
  }

  Future<void> _delete(BuildContext context) async {
    CalendarSeriesScope? scope;
    final scoped =
        widget.event.repeat != CalendarRepeat.none &&
        widget.deleteOccurrence != null;
    if (scoped) {
      scope = await showDialog<CalendarSeriesScope>(
        context: context,
        builder: (ctx) => CalendarSeriesScopeDialog(
          title: widget.event.title,
          action: CalendarSeriesAction.delete,
          onThisEvent: () => Navigator.of(ctx).pop(CalendarSeriesScope.one),
          onThisAndFollowing: () =>
              Navigator.of(ctx).pop(CalendarSeriesScope.following),
          onAllEvents: () => Navigator.of(ctx).pop(CalendarSeriesScope.all),
          onCancel: () => Navigator.of(ctx).pop(),
        ),
      );
      if (scope == null || !mounted) return;
    } else {
      final title = widget.event.title.trim();
      final confirmed = await confirmDestructive(
        context,
        title: title.isEmpty ? 'Delete this event?' : 'Delete $title?',
        body: widget.event.repeat != CalendarRepeat.none
            ? 'Every time it repeats is deleted too.'
            : 'It is removed from the calendar for everyone.',
        keyPrefix: 'delete_event',
      );
      if (!confirmed || !mounted) return;
    }
    setState(() {
      _isDeleting = true;
      _deleteError = null;
    });
    var deleted = false;
    try {
      if (scope != null) {
        await widget.deleteOccurrence!(widget.occurrence, scope);
      } else {
        await widget.delete(widget.event.id);
      }
      deleted = true;
    } catch (e) {
      if (mounted) {
        _deleteError = Errors.message(e, 'delete the event');
      }
    } finally {
      if (mounted) {
        setState(() => _isDeleting = false);
      }
    }
    if (deleted && mounted) widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    final span = widget.photos;
    return ListenableBuilder(
      listenable: Listenable.merge([?span]),
      builder: (context, _) => CalendarEventDetails(
        event: widget.occurrence,
        today: widget.today,
        notes: widget.event.notes,
        owner: widget.event.owner,
        showPeople: widget.showPeople,
        avatarBuilder: (context, name, size) {
          final person = widget.people
              .where((p) => p.username == name)
              .firstOrNull;
          if (person == null) {
            return QuarkAvatar(id: name, name: name, size: size);
          }
          return UserAvatar(
            userId: person.id,
            name: name,
            version: person.avatarUpdatedAt,
            size: size,
          );
        },
        photos: span == null || span.photos.isEmpty
            ? null
            : CalendarEventPhotoStrip(
                photos: span.photos,
                total: span.total,
                thumbnailBuilder: (context, photo) => PhotoThumbnail(
                  url: span.thumbnailUrl(photo.id),
                  path: span.thumbnailSource(photo.id)?.path,
                  serial: span.thumbnailSource(photo.id)?.serial,
                ),
                onOpen: (photo) =>
                    openTakenSpanPhoto(context, span, span.indexOf(photo.id)),
                onSeeAll: widget.onSeeAllPhotos ?? () {},
              ),
        isBusy: _isDeleting,
        error: _deleteError,
        onEdit: widget.onEdit,
        onCopy: widget.onCopy,
        onDelete: () => _delete(context),
        onClose: widget.onClose,
        onOpenPlace: widget.onOpenPlace,
        onOpenLink: widget.onOpenLink,
        onCallPhone: widget.onCallPhone,
      ),
    );
  }
}
