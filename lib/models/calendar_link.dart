/// The state of the account's calendar link (#4872), as
/// `/api/v0/calendar/ical/link` reports it: whether it is on, when it was
/// made and last read, and whether the old link stopped working. [url] is
/// set only in the answer to the request that made the link, the one time
/// the Quark can show it.
class CalendarLink {
  /// Creates a link state.
  const CalendarLink({
    this.enabled = false,
    this.url,
    this.createdAt,
    this.lastUsedAt,
    this.changed = false,
  });

  /// Reads the server's JSON.
  factory CalendarLink.fromJson(Map<String, dynamic> json) => CalendarLink(
    enabled: json['enabled'] as bool? ?? false,
    url: json['url'] as String?,
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
    lastUsedAt: DateTime.tryParse(json['lastUsedAt'] as String? ?? ''),
    changed: json['changed'] as bool? ?? false,
  );

  /// Whether the account has a link that works.
  final bool enabled;

  /// The link, only right after it was made.
  final String? url;

  /// When the link was made.
  final DateTime? createdAt;

  /// When a calendar app last read the calendar with the link; null when
  /// none has.
  final DateTime? lastUsedAt;

  /// Whether the account's old link, which carried its sign-in, stopped
  /// working and no new one has been made yet.
  final bool changed;
}
