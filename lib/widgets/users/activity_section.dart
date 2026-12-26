import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/activity_controller.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/activity_event.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/activity_text.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/relative_time.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One view of the audit log (#5448), as plain sentences: what was done to
/// the signed-in account, shown as Account activity in Settings › Account,
/// or with [household] every account's events, shown to an admin as the
/// Activity log in Settings › People.
///
/// Nobody can change the log from here, an admin included: it is only read.
/// Showing it tells the Quark the events were seen, which clears the bell's
/// notice about them.
///
/// Owns an [ActivityController] and loads it unless [controller] is
/// supplied, in which case the caller loads it, as the People tab does with
/// the rest of its sections.
class ActivitySection extends StatefulWidget {
  /// Creates the section, using the real service unless [controller] is
  /// given.
  const ActivitySection({this.household = false, this.controller, super.key});

  /// Whether this is the admin's log of every account, not the account's
  /// own.
  final bool household;

  /// Supplied by a caller that loads it, or by a test. Created, loaded and
  /// disposed here when null.
  final ActivityController? controller;

  @override
  State<ActivitySection> createState() => _ActivitySectionState();
}

class _ActivitySectionState extends State<ActivitySection> {
  late final ActivityController _controller =
      widget.controller ??
      (widget.household
          ? ActivityController.household(onSeen: _refetchBell)
          : ActivityController.account(onSeen: _refetchBell));

  static void _refetchBell() => NotificationsController.instance.load();

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) _controller.load();
  }

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  ActivityItem _item(ActivityEvent event, MaterialLocalizations localizations) {
    final age = DateTime.now().difference(event.occurredAt);
    return ActivityItem(
      id: event.id,
      icon: ActivityText.icon(event.action),
      text: ActivityText.sentence(
        action: event.action,
        actor: event.actor,
        target: event.target,
        scope: event.scope,
        self: AppSettings.instance.username,
      ),
      when: age.inDays < 7
          ? formatRelative(event.occurredAt)
          : localizations.formatShortDate(event.occurredAt),
      detail: event.reason.isEmpty ? '' : 'Reason: ${event.reason}',
    );
  }

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    final tokens = QuarkTokens.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final c = _controller;
        final loadError = c.error;
        final moreError = c.moreError;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ActivityList(
              items: [
                for (final event in c.events) _item(event, localizations),
              ],
              isLoading: !c.hasLoaded && loadError == null,
              error: c.hasLoaded || loadError == null
                  ? null
                  : Errors.message(
                      loadError,
                      widget.household
                          ? 'load the activity log'
                          : 'load your account activity',
                    ),
              emptyHeadline: widget.household
                  ? 'No activity yet'
                  : 'Nothing has been done to your account',
              hasMore: c.hasMore,
              isLoadingMore: c.isLoadingMore,
              onShowOlder: c.loadMore,
            ),
            if (moreError != null)
              Text(
                Errors.message(moreError, 'load older activity'),
                style: TextStyle(color: tokens.error),
              ),
          ],
        );
      },
    );
  }
}
