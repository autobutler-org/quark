import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/calendar_editor_controller.dart';
import 'package:quark/controllers/taken_span_controller.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/utils/file_browser_dialog_utils.dart';
import 'package:quark/widgets/photos/open_taken_span_photo.dart';
import 'package:quark/widgets/photos/photo_thumbnail.dart';
import 'package:quark/widgets/users/user_avatar.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The event form wired to its [CalendarEditorController]: the package's
/// [CalendarEventEditor] rebuilt on every change, closing itself once a save
/// or a delete goes through.
///
/// Delete asks first: a scope question for a repeating event (#4818), or a
/// confirmation dialog for a one-off event. Saving a changed repeating event
/// asks the same scope question. The form closes on a successful save or
/// delete, and stays open with the error on a failed one.
///
/// For a past event, [photos] holds what was taken during the occurrence
/// opened (#4830). They show under the title once they arrive, and the form
/// never waits for them. With none, nothing shows.
///
/// The line under the reminder choices says whether this phone alerts, from
/// [alerts] (#4845).
///
/// The **Who** row offers [people], the household, each with their profile
/// picture (#4835). The reminder row names whoever else a reminder goes to,
/// leaving out [me], the person editing (#4857).
class CalendarEventEditorHost extends StatelessWidget {
  /// Creates the form for [editor].
  const CalendarEventEditorHost({
    required this.editor,
    this.photos,
    this.onSeeAllPhotos,
    this.alerts,
    this.people = const [],
    this.me,
    this.isPlan = false,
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

  /// The household, whom the event can be for.
  final List<CalendarPerson> people;

  /// The signed-in account's username, or null when unknown.
  final String? me;

  /// Whether the form plans an event from a chat channel (#5639).
  final bool isPlan;

  Future<void> _save(BuildContext context) async {
    CalendarSeriesScope? scope;
    if (editor.needsSaveScope) {
      scope = await showDialog<CalendarSeriesScope>(
        context: context,
        builder: (ctx) => CalendarSeriesScopeDialog(
          title: editor.draft.savedTitle,
          action: CalendarSeriesAction.edit,
          initialFocus: editor.defaultSaveScope,
          onThisEvent: editor.offersThisEventOnSave
              ? () => Navigator.of(ctx).pop(CalendarSeriesScope.one)
              : null,
          onThisAndFollowing: () =>
              Navigator.of(ctx).pop(CalendarSeriesScope.following),
          onAllEvents: () => Navigator.of(ctx).pop(CalendarSeriesScope.all),
          onCancel: () => Navigator.of(ctx).pop(),
        ),
      );
      if (scope == null || !context.mounted) return;
    }
    if (await editor.submit(scope: scope) && context.mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _delete(BuildContext context) async {
    CalendarSeriesScope? scope;
    if (editor.editsSeries) {
      scope = await showDialog<CalendarSeriesScope>(
        context: context,
        builder: (ctx) => CalendarSeriesScopeDialog(
          title: editor.draft.savedTitle,
          action: CalendarSeriesAction.delete,
          onThisEvent: () => Navigator.of(ctx).pop(CalendarSeriesScope.one),
          onThisAndFollowing: () =>
              Navigator.of(ctx).pop(CalendarSeriesScope.following),
          onAllEvents: () => Navigator.of(ctx).pop(CalendarSeriesScope.all),
          onCancel: () => Navigator.of(ctx).pop(),
        ),
      );
      if (scope == null || !context.mounted) return;
    } else {
      final title = editor.draft.savedTitle;
      final confirmed = await confirmDestructive(
        context,
        title: title.isEmpty ? 'Delete this event?' : 'Delete $title?',
        body: editor.draft.isPrivate
            ? 'It is removed from your calendar.'
            : 'It is removed from the calendar for everyone.',
        keyPrefix: 'delete_event',
      );
      if (!confirmed || !context.mounted) return;
    }
    if (await editor.remove(scope: scope) && context.mounted) {
      Navigator.of(context).pop();
    }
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
        people: [for (final person in people) person.username],
        me: me,
        avatarBuilder: (context, name, size) {
          final person = people.firstWhere((p) => p.username == name);
          return UserAvatar(
            userId: person.id,
            name: name,
            version: person.avatarUpdatedAt,
            size: size,
          );
        },
        draft: editor.draft,
        isNew: editor.isNew,
        isPlan: isPlan,
        isOwner: editor.isOwner,
        hasOwner: editor.hasOwner,
        isSaving: editor.isSaving,
        timeError: editor.timeError,
        repeatError: editor.repeatError,
        yearError: editor.yearError,
        saveError: editor.saveError,
        onChanged: editor.update,
        onSave: editor.canSave ? () => _save(context) : null,
        onCancel: () => Navigator.of(context).pop(),
        onDelete: editor.isNew ? null : () => _delete(context),
      ),
    );
  }
}
