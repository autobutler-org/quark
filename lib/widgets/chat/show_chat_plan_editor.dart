import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/calendar_editor_controller.dart';
import 'package:quark/controllers/chat_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/calendar/ask_for_calendar_alerts.dart';
import 'package:quark/widgets/calendar/calendar_event_editor_host.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Opens the event form over the open channel (#5639): a bottom sheet on a
/// phone, a dialog on a wider screen, as the poll form is. Post saves the
/// event to Calendar, for the whole household unless the form says otherwise,
/// and then posts a poll about it through [chat]'s `postPlan`. Completes when
/// the form closes.
///
/// When the event is saved but the post fails, the form stays open saying so,
/// and Post again updates that event rather than making a second one.
Future<void> showChatPlanEditor(
  BuildContext context, {
  required ChatController chat,
  CalendarAlertsController? alerts,
}) async {
  final phoneAlerts = alerts ?? CalendarAlertsController.instance;
  final now = DateTime.now();
  CalendarEvent? saved;
  final editor = CalendarEditorController(
    draft: CalendarEventDraft.at(
      DateTime(now.year, now.month, now.day, now.hour + 1),
    ).copyWith(household: true),
    me: AppSettings.instance.username,
    save: (draft, {id, scope}) async {
      final event = await chat.plans.saveEvent(draft, id: saved?.id);
      saved = event;
      if (!await chat.postPlan(event)) {
        throw const MessageException(Errors.chatPlanNotPosted);
      }
    },
    delete: (id, {scope}) async {},
  );
  // Not disposed: the form still rebuilds from both while it animates out.
  final people = ValueNotifier<List<CalendarPerson>>(const []);
  unawaited(
    chat.plans.listPeople().then((household) => people.value = household)
    // Without the household the form leaves its Who row out.
    .catchError((Object e) {
      debugPrint('chat: no household for the event form: $e');
      return const <CalendarPerson>[];
    }),
  );
  unawaited(
    chat.plans.reminderMinutes().then((minutes) {
      final draft = editor.draft;
      if (minutes == null || draft.reminderMinutes != null || draft.allDay) {
        return;
      }
      editor.update(draft.copyWith(reminderMinutes: minutes));
    }),
  );
  Widget form(BuildContext ctx) => ValueListenableBuilder(
    valueListenable: people,
    builder: (ctx, household, _) => CalendarEventEditorHost(
      editor: editor,
      alerts: phoneAlerts,
      people: household,
      me: AppSettings.instance.username,
      isPlan: true,
    ),
  );
  if (MediaQuery.sizeOf(context).width < QuarkBarChip.compactBreakpoint) {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => Padding(
        // The keyboard pushes the form up rather than covering Post.
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: FractionallySizedBox(heightFactor: 0.92, child: form(ctx)),
      ),
    );
  } else {
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 760),
          child: form(ctx),
        ),
      ),
    );
  }
  if (saved?.reminderMinutes != null && context.mounted) {
    await askForCalendarAlerts(context, phoneAlerts);
  }
}
