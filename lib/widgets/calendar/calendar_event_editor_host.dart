import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/calendar_editor_controller.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/photos/open_taken_span_photo.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The event form wired to its [CalendarEditorController]: the package's
/// [CalendarEventEditor] rebuilt on every change, closing itself once a save
/// or a delete goes through.
///
/// Delete asks first. The form closes on a successful save or delete, and
/// stays open with the error on a failed one.
///
/// For a past event, [photos] holds what was taken during the occurrence
/// opened (#4830). They show under the title once they arrive, and the form
/// never waits for them. With none, nothing shows.
///
/// The line under the reminder choices says whether this phone alerts, from
/// [alerts] (#4845).
class CalendarEventEditorHost extends StatelessWidget {
  /// Creates the form for [editor].
  const CalendarEventEditorHost({
    required this.editor,
    this.photos,
    this.onSeeAllPhotos,
    this.alerts,
    super.key,
  });

  /// The open form's state.
  final CalendarEditorController editor;

  /// The photos taken during the event, or null for an event never asked
  /// about: a new one, or one still to come.
  final TakenSpanController? photos;

  /// Opens every photo taken during the event.
  final VoidCallback? onSeeAllPhotos;

  /// Whether this phone alerts; the app's [CalendarAlertsController] when
  /// null.
  final CalendarAlertsController? alerts;

  Future<void> _delete(BuildContext context) async {
    final title = editor.draft.title.trim();
    final confirmed = await confirmDestructive(
      context,
      title: title.isEmpty ? 'Delete this event?' : 'Delete $title?',
      body: editor.editsSeries
          ? 'Every time it repeats is deleted too.'
          : 'It is removed from the calendar for everyone.',
      keyPrefix: 'delete_event',
    );
    if (!confirmed) return;
    if (await editor.remove() && context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final span = photos;
    final phoneAlerts = alerts ?? CalendarAlertsController.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([editor, phoneAlerts, ?span]),
      builder: (context, _) => CalendarEventEditor(
        phoneAlerts: phoneAlerts.phoneAlerts,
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
                onSeeAll: onSeeAllPhotos ?? () {},
              ),
        draft: editor.draft,
        isNew: editor.isNew,
        editsSeries: editor.editsSeries,
        isSaving: editor.isSaving,
        timeError: editor.timeError,
        repeatError: editor.repeatError,
        saveError: editor.saveError,
        onChanged: editor.update,
        onSave: editor.canSave
            ? () async {
                if (await editor.submit() && context.mounted) {
                  Navigator.of(context).pop();
                }
              }
            : null,
        onCancel: () => Navigator.of(context).pop(),
        onDelete: editor.isNew ? null : () => _delete(context),
      ),
    );
  }
}
