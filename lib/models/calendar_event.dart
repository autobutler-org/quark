import 'package:quark_widgets/quark_widgets.dart';

/// A stored event of the household calendar, as `/api/v0/calendar/events`
/// returns it: a one-off event, or a repeating event's series.
///
/// The Quark stores times in UTC. A timed event's [start] and [end] are
/// instants; an all-day event's are midnight UTC standing for calendar dates,
/// with [end] exclusive. [localStart] and [localEnd] turn both into the local
/// wall-clock times the calendar widgets draw. A series' [repeatUntil] is a
/// date in the same way, and [localRepeatUntil] is it on the local calendar.
/// [excludedStarts] are occurrence starts a series skips (#3215).
///
/// Who it is for (#4835): [people] by username, or the whole [household],
/// and [forMe] when that takes in the signed-in account. An event that
/// names nobody counts as its creator's, [owner]; [whose] and [isFor] read
/// it that way.
class CalendarEvent {
  const CalendarEvent({
    required this.id,
    required this.title,
    required this.start,
    required this.end,
    this.notes = '',
    this.location = '',
    this.allDay = false,
    this.timeZone = '',
    this.repeat = CalendarRepeat.none,
    this.repeatUntil,
    this.excludedStarts = const [],
    this.reminderMinutes,
    this.colorIndex = 0,
    this.autoColor = false,
    this.owner = '',
    this.mine = false,
    this.calendarId = 0,
    this.readOnly = false,
    this.people = const [],
    this.household = false,
    this.forMe = false,
  });

  factory CalendarEvent.fromJson(Map<String, dynamic> json) => CalendarEvent(
    id: json['id'] as int,
    title: json['title'] as String? ?? '',
    notes: json['notes'] as String? ?? '',
    location: json['location'] as String? ?? '',
    start: DateTime.parse(json['start'] as String).toUtc(),
    end: DateTime.parse(json['end'] as String).toUtc(),
    allDay: json['allDay'] as bool? ?? false,
    timeZone: json['timeZone'] as String? ?? '',
    repeat: repeatFromWire(json['repeat'] as String?),
    // A Quark from before #2524 sends none, and a series without one
    // repeats forever.
    repeatUntil: switch (json['repeatUntil']) {
      final String until => DateTime.parse(until).toUtc(),
      _ => null,
    },
    excludedStarts: [
      for (final raw in json['excludedStarts'] as List<dynamic>? ?? const [])
        DateTime.parse(raw as String).toUtc(),
    ],
    reminderMinutes: json['reminderMinutes'] as int?,
    // Null is the household's neutral color (#4838); a Quark from before
    // always sends a color.
    colorIndex: json['colorIndex'] as int?,
    autoColor: json['autoColor'] as bool? ?? false,
    owner: json['owner'] as String? ?? '',
    mine: json['mine'] as bool? ?? false,
    calendarId: json['calendarId'] as int? ?? 0,
    readOnly: json['readOnly'] as bool? ?? false,
    people: [
      for (final name in json['people'] as List<dynamic>? ?? const [])
        name as String,
    ],
    household: json['household'] as bool? ?? false,
    // A Quark from before #4833 does not say: an event was its creator's.
    forMe: json['forMe'] as bool? ?? json['mine'] as bool? ?? false,
  );

  final int id;
  final String title;
  final String notes;
  final String location;

  /// The first occurrence's start, in UTC.
  final DateTime start;

  /// The first occurrence's end, in UTC, exclusive.
  final DateTime end;

  final bool allDay;

  /// The IANA zone the event was made in, when the client knew it.
  final String timeZone;

  final CalendarRepeat repeat;

  /// The last date the series repeats on, inclusive, as midnight UTC standing
  /// for that date; null repeats forever (#2524).
  final DateTime? repeatUntil;

  /// Occurrence starts this series skips, in UTC. Empty when it skips none
  /// (#3215).
  final List<DateTime> excludedStarts;

  /// Minutes before the start its reminder is due, or null for none.
  final int? reminderMinutes;

  /// Which of `QuarkTokens.eventColors` it is drawn in, or null for the
  /// household's neutral color: the one someone gave it, or with [autoColor]
  /// the color of the people it is for (#4838).
  final int? colorIndex;

  /// Whether nobody gave it a color, so it follows the people it is for.
  /// The editor opens it on Automatic.
  final bool autoColor;

  /// The username of the account that created it, or empty for an event
  /// with no owner (#2544).
  final String owner;

  /// Whether the signed-in account created it.
  final bool mine;

  /// The calendar it belongs to: the household's own, or a followed one
  /// (#4882). Zero from a Quark that does not say.
  final int calendarId;

  /// Whether it belongs to a followed calendar, which the Quark refuses to
  /// change (#4885). It opens to be read, and is copied rather than edited.
  final bool readOnly;

  /// The usernames of the accounts it is for (#4833), or empty while
  /// [household] is set or when it names nobody.
  final List<String> people;

  /// Whether it is for the whole household, people who join later included.
  final bool household;

  /// Whether it is for the signed-in account: the household's, one that
  /// names them, or one they added that names nobody. What **My events**
  /// shows.
  final bool forMe;

  /// The usernames it is for as the calendar shows them: [people], or its
  /// [owner] when it names nobody, and empty for the [household] or an event
  /// with neither.
  List<String> get whose => household
      ? const []
      : people.isNotEmpty
      ? people
      : [if (owner.isNotEmpty) owner];

  /// Whether it is for [username]: the household's, or one of [whose].
  bool isFor(String username) => household || whose.contains(username);

  /// Whether [account] is reminded of it (#4857), by
  /// [CalendarReminders.reminds]: when it is for them, when it names nobody
  /// and has no [owner], or always with [everyone], their choice to be
  /// reminded of everyone's events. Phone alerts, the morning summary and the
  /// reminder bar all ask this.
  bool remindsAccount(String? account, {bool everyone = false}) =>
      CalendarReminders.reminds(
        account: account ?? '',
        people: people,
        household: household,
        owner: owner,
        everyone: everyone,
      );

  /// The first occurrence's start on the local clock: midnight on its date
  /// for an all-day event, wherever the viewer is.
  DateTime get localStart =>
      allDay ? DateTime(start.year, start.month, start.day) : start.toLocal();

  /// The first occurrence's end on the local clock. See [localStart].
  DateTime get localEnd =>
      allDay ? DateTime(end.year, end.month, end.day) : end.toLocal();

  /// [repeatUntil] as a local date, the same date wherever it is read.
  DateTime? get localRepeatUntil => switch (repeatUntil) {
    final until? => DateTime(until.year, until.month, until.day),
    null => null,
  };

  /// This timed event with its first occurrence moved to run from [start] to
  /// [end] on the local clock, everything else kept: what the calendar shows
  /// while a drag's save is on its way.
  CalendarEvent movedTo(DateTime start, DateTime end) => CalendarEvent(
    id: id,
    title: title,
    notes: notes,
    location: location,
    start: start.toUtc(),
    end: end.toUtc(),
    allDay: allDay,
    timeZone: timeZone,
    repeat: repeat,
    repeatUntil: repeatUntil,
    excludedStarts: excludedStarts,
    reminderMinutes: reminderMinutes,
    colorIndex: colorIndex,
    autoColor: autoColor,
    owner: owner,
    mine: mine,
    calendarId: calendarId,
    readOnly: readOnly,
    people: people,
    household: household,
    forMe: forMe,
  );

  /// A copy with the given fields replaced. [clearRepeatUntil] drops the
  /// last date; otherwise [repeatUntil] replaces it when set.
  CalendarEvent copyWith({
    CalendarRepeat? repeat,
    DateTime? repeatUntil,
    bool clearRepeatUntil = false,
    List<DateTime>? excludedStarts,
  }) => CalendarEvent(
    id: id,
    title: title,
    notes: notes,
    location: location,
    start: start,
    end: end,
    allDay: allDay,
    timeZone: timeZone,
    repeat: repeat ?? this.repeat,
    repeatUntil: clearRepeatUntil ? null : (repeatUntil ?? this.repeatUntil),
    excludedStarts: excludedStarts ?? this.excludedStarts,
    reminderMinutes: reminderMinutes,
    colorIndex: colorIndex,
    autoColor: autoColor,
    owner: owner,
    mine: mine,
    calendarId: calendarId,
    readOnly: readOnly,
    people: people,
    household: household,
    forMe: forMe,
  );

  /// The event as the editor opens it, or at [occurrence]'s local dates and
  /// times when editing a specific occurrence of a repeating event (#4818).
  CalendarEventDraft toDraft({CalendarEventItem? occurrence}) =>
      CalendarEventDraft(
        title: title,
        start: occurrence?.start ?? localStart,
        end: occurrence?.end ?? localEnd,
        allDay: allDay,
        repeat: repeat,
        repeatUntil: localRepeatUntil,
        reminderMinutes: reminderMinutes,
        colorIndex: autoColor ? null : colorIndex,
        location: location,
        notes: notes,
        // Saved back, an event that named nobody names its creator: the same
        // thing, said out loud.
        people: whose,
        household: household,
      );

  /// Reads the wire name of a repeat preset; an unknown one is none.
  static CalendarRepeat repeatFromWire(String? name) => CalendarRepeat.values
      .firstWhere((r) => r.name == name, orElse: () => CalendarRepeat.none);

  /// The body of a create or update for [draft]: local times sent as UTC, and
  /// an all-day draft's dates, like a series' last date, as midnight UTC.
  static Map<String, dynamic> requestBody(
    CalendarEventDraft draft, {
    String timeZone = '',
    List<DateTime> excludedStarts = const [],
  }) {
    String date(DateTime local) =>
        DateTime.utc(local.year, local.month, local.day).toIso8601String();
    String wire(DateTime local) =>
        draft.allDay ? date(local) : local.toUtc().toIso8601String();
    final until = draft.savedRepeatUntil;
    return {
      'title': draft.title.trim(),
      'notes': draft.notes,
      'location': draft.location.trim(),
      'start': wire(draft.start),
      'end': wire(draft.end),
      'allDay': draft.allDay,
      'timeZone': timeZone,
      'repeat': draft.repeat.name,
      'repeatUntil': until == null ? null : date(until),
      if (draft.repeat != CalendarRepeat.none && excludedStarts.isNotEmpty)
        'excludedStarts': [
          for (final start in excludedStarts) start.toUtc().toIso8601String(),
        ],
      'reminderMinutes': draft.reminderMinutes,
      // Null leaves the color to the event's people (#4838).
      'colorIndex': draft.colorIndex,
      // Sending them replaces who the event is for (#4833).
      'people': draft.household ? const <String>[] : draft.people,
      'household': draft.household,
    };
  }
}
