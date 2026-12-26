/// One event of the audit log, as `GET /api/v0/account/activity` and
/// `GET /api/v0/admin/activity` list it (#5448): who did what to which
/// account, and when.
class ActivityEvent {
  /// Creates an event.
  const ActivityEvent({
    required this.id,
    required this.occurredAt,
    required this.action,
    this.actor = '',
    this.target = '',
    this.scope = '',
    this.reason = '',
  });

  /// The event's id. It grows with every event, so it pages the list.
  final int id;

  /// When it happened, in local time.
  final DateTime occurredAt;

  /// What happened, as the Quark names it: `account.promoted_admin`.
  final String action;

  /// The username of who did it, as it was then. Empty means the Quark
  /// itself.
  final String actor;

  /// The username of the account it was done to, as it was then.
  final String target;

  /// What was acted on: a folder's path, `group:Parents` or
  /// `share_link:Vacation`. Empty when the account itself was.
  final String scope;

  /// The note the actor wrote, if any.
  final String reason;

  /// The event in [json], or null when it has no id or action, so one a
  /// newer Quark shapes differently is skipped rather than breaking the list.
  static ActivityEvent? tryFromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = (json['id'] as num?)?.toInt();
    final action = json['action'];
    if (id == null || action is! String || action.isEmpty) return null;
    return ActivityEvent(
      id: id,
      occurredAt:
          (DateTime.tryParse(json['occurredAt'] as String? ?? '') ??
                  DateTime.fromMillisecondsSinceEpoch(0))
              .toLocal(),
      action: action,
      actor: json['actor'] as String? ?? '',
      target: json['target'] as String? ?? '',
      scope: json['scope'] as String? ?? '',
      reason: json['reason'] as String? ?? '',
    );
  }
}

/// One page of the audit log, newest first.
class ActivityPage {
  /// Creates a page.
  const ActivityPage({required this.events, this.nextBefore});

  /// The page's events, newest first.
  final List<ActivityEvent> events;

  /// What to ask the next, older page with. Null on the last page.
  final int? nextBefore;

  /// The page in a list route's [json] body.
  factory ActivityPage.fromJson(Map<String, dynamic> json) {
    final next = (json['nextBefore'] as num?)?.toInt();
    return ActivityPage(
      events: (json['events'] as List? ?? const [])
          .map(ActivityEvent.tryFromJson)
          .nonNulls
          .toList(growable: false),
      nextBefore: next != null && next > 0 ? next : null,
    );
  }
}
