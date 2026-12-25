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
    this.repeatInterval = 1,
    this.repeatWeekdays = const [],
    this.repeatMonthlyBy = CalendarMonthlyBy.date,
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
    this.kind = CalendarEventKind.event,
    this.isPrivate = false,
    this.syncVersion = 0,
    this.updatedAt,
  });

  factory CalendarEvent.fromJson(Map<String, dynamic> json) {
    final parsed = _parseRepeatFromJson(json);
    return CalendarEvent(
      id: json['id'] as int,
      title: json['title'] as String? ?? '',
      notes: json['notes'] as String? ?? '',
      location: json['location'] as String? ?? '',
      start: DateTime.parse(json['start'] as String).toUtc(),
      end: DateTime.parse(json['end'] as String).toUtc(),
      allDay: json['allDay'] as bool? ?? false,
      timeZone: json['timeZone'] as String? ?? '',
      repeat: parsed.repeat,
      repeatInterval: parsed.interval,
      repeatWeekdays: parsed.weekdays,
      repeatMonthlyBy: parsed.monthlyBy,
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
      kind: kindFromWire(json['kind'] as String?),
      isPrivate: json['private'] as bool? ?? false,
      syncVersion: (json['syncVersion'] as num?)?.toInt() ?? 0,
      updatedAt: switch (json['updatedAt']) {
        final String raw => DateTime.tryParse(raw)?.toUtc(),
        _ => null,
      },
    );
  }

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

  /// How many periods pass between occurrences, 1 to 99 (#4814).
  final int repeatInterval;

  /// Chosen weekdays (`DateTime.monday`..`DateTime.sunday`) for a weekly
  /// series; empty repeats on the first occurrence's weekday (#4814).
  final List<int> repeatWeekdays;

  /// How a monthly series chooses its day in each month (#4814).
  final CalendarMonthlyBy repeatMonthlyBy;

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

  /// Whether this is an ordinary event, a birthday or an anniversary (#4820).
  final CalendarEventKind kind;

  /// Whether only its owner can see or change this event (#4840).
  final bool isPrivate;

  /// Monotonic server revision bumped on every change (#4890, #5484).
  final int syncVersion;

  /// When this event was last updated on the server, in UTC (#4890, #5484).
  final DateTime? updatedAt;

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
        isPrivate: isPrivate,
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
    repeatInterval: repeatInterval,
    repeatWeekdays: repeatWeekdays,
    repeatMonthlyBy: repeatMonthlyBy,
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
    kind: kind,
    isPrivate: isPrivate,
    syncVersion: syncVersion,
    updatedAt: updatedAt,
  );

  /// A copy with the given fields replaced. [clearRepeatUntil] drops the
  /// last date; otherwise [repeatUntil] replaces it when set.
  CalendarEvent copyWith({
    int? id,
    String? title,
    String? notes,
    String? location,
    DateTime? start,
    DateTime? end,
    bool? allDay,
    String? timeZone,
    CalendarRepeat? repeat,
    int? repeatInterval,
    List<int>? repeatWeekdays,
    CalendarMonthlyBy? repeatMonthlyBy,
    DateTime? repeatUntil,
    bool clearRepeatUntil = false,
    List<DateTime>? excludedStarts,
    int? reminderMinutes,
    bool clearReminder = false,
    int? colorIndex,
    bool clearColorIndex = false,
    bool? autoColor,
    String? owner,
    bool? mine,
    int? calendarId,
    bool? readOnly,
    List<String>? people,
    bool? household,
    bool? forMe,
    CalendarEventKind? kind,
    bool? isPrivate,
    int? syncVersion,
    DateTime? updatedAt,
  }) => CalendarEvent(
    id: id ?? this.id,
    title: title ?? this.title,
    notes: notes ?? this.notes,
    location: location ?? this.location,
    start: start ?? this.start,
    end: end ?? this.end,
    allDay: allDay ?? this.allDay,
    timeZone: timeZone ?? this.timeZone,
    repeat: repeat ?? this.repeat,
    repeatInterval: repeatInterval ?? this.repeatInterval,
    repeatWeekdays: repeatWeekdays ?? this.repeatWeekdays,
    repeatMonthlyBy: repeatMonthlyBy ?? this.repeatMonthlyBy,
    repeatUntil: clearRepeatUntil ? null : (repeatUntil ?? this.repeatUntil),
    excludedStarts: excludedStarts ?? this.excludedStarts,
    reminderMinutes: clearReminder
        ? null
        : (reminderMinutes ?? this.reminderMinutes),
    colorIndex: clearColorIndex ? null : (colorIndex ?? this.colorIndex),
    autoColor: autoColor ?? this.autoColor,
    owner: owner ?? this.owner,
    mine: mine ?? this.mine,
    calendarId: calendarId ?? this.calendarId,
    readOnly: readOnly ?? this.readOnly,
    people: people ?? this.people,
    household: household ?? this.household,
    forMe: forMe ?? this.forMe,
    kind: kind ?? this.kind,
    isPrivate: isPrivate ?? this.isPrivate,
    syncVersion: syncVersion ?? this.syncVersion,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  /// The event as the editor opens it, or at [occurrence]'s local dates and
  /// times when editing a specific occurrence of a repeating event (#4818).
  /// Special occasions keep their stored starting date (the birth or
  /// anniversary year, or [CalendarEventKind.noYear]) for the short form
  /// (#4820).
  CalendarEventDraft toDraft({
    CalendarEventItem? occurrence,
  }) => CalendarEventDraft(
    title: kind.isSpecial ? CalendarLabels.occasionName(kind, title) : title,
    start: kind.isSpecial ? localStart : (occurrence?.start ?? localStart),
    end: kind.isSpecial ? localEnd : (occurrence?.end ?? localEnd),
    allDay: allDay,
    repeat: repeat,
    repeatInterval: repeatInterval,
    repeatWeekdays: repeatWeekdays,
    repeatMonthlyBy: repeatMonthlyBy,
    repeatUntil: localRepeatUntil,
    reminderMinutes: reminderMinutes,
    colorIndex: autoColor ? null : colorIndex,
    location: location,
    notes: notes,
    // Saved back, an event that named nobody names its creator: the same
    // thing, said out loud.
    people: whose,
    household: household,
    kind: kind,
    occasionYear: kind.isSpecial && localStart.year != CalendarEventKind.noYear
        ? '${localStart.year}'
        : '',
    isPrivate: isPrivate,
  );

  /// Reads the wire name of an event kind (#4820); absent, empty or unknown is
  /// [CalendarEventKind.event].
  static CalendarEventKind kindFromWire(String? name) => switch (name) {
    'birthday' => CalendarEventKind.birthday,
    'anniversary' => CalendarEventKind.anniversary,
    _ => CalendarEventKind.event,
  };

  /// Wire name for [kind]: empty string for an ordinary event, `"birthday"` or
  /// `"anniversary"` otherwise.
  static String kindToWire(CalendarEventKind kind) => switch (kind) {
    CalendarEventKind.event => '',
    CalendarEventKind.birthday => 'birthday',
    CalendarEventKind.anniversary => 'anniversary',
  };

  /// Reads the wire name of a repeat cadence; null or empty is
  /// [CalendarRepeat.none], and an unrecognized value is
  /// [CalendarRepeat.unknown] so its rule is never silently dropped (#4815).
  static CalendarRepeat repeatFromWire(String? name) => switch (name) {
    null || '' || 'none' => CalendarRepeat.none,
    'daily' => CalendarRepeat.daily,
    'weekly' => CalendarRepeat.weekly,
    'monthly' => CalendarRepeat.monthly,
    'yearly' => CalendarRepeat.yearly,
    _ => CalendarRepeat.unknown,
  };

  /// Reads a canonical weekday wire name (`mon`..`sun`) into
  /// `DateTime.monday`..`DateTime.sunday`, or null when unknown.
  static int? weekdayFromWire(String name) => switch (name) {
    'mon' => DateTime.monday,
    'tue' => DateTime.tuesday,
    'wed' => DateTime.wednesday,
    'thu' => DateTime.thursday,
    'fri' => DateTime.friday,
    'sat' => DateTime.saturday,
    'sun' => DateTime.sunday,
    _ => null,
  };

  /// Canonical wire name (`mon`..`sun`) for `DateTime.monday`..`DateTime.sunday`.
  static String weekdayToWire(int weekday) => switch (weekday) {
    DateTime.monday => 'mon',
    DateTime.tuesday => 'tue',
    DateTime.wednesday => 'wed',
    DateTime.thursday => 'thu',
    DateTime.friday => 'fri',
    DateTime.saturday => 'sat',
    DateTime.sunday => 'sun',
    _ => throw ArgumentError.value(weekday, 'weekday', 'must be 1..7'),
  };

  /// Reads `repeatMonthlyBy` (`""`, `"date"`, `"weekday"`, `"last_weekday"`),
  /// or null when unknown.
  static CalendarMonthlyBy? monthlyByFromWire(String? name) => switch (name) {
    null || '' || 'date' => CalendarMonthlyBy.date,
    'weekday' => CalendarMonthlyBy.weekday,
    'last_weekday' => CalendarMonthlyBy.lastWeekday,
    _ => null,
  };

  /// Wire name for [by]: empty string for [CalendarMonthlyBy.date], `"weekday"`
  /// or `"last_weekday"` otherwise.
  static String monthlyByToWire(CalendarMonthlyBy by) => switch (by) {
    CalendarMonthlyBy.date => '',
    CalendarMonthlyBy.weekday => 'weekday',
    CalendarMonthlyBy.lastWeekday => 'last_weekday',
  };

  static ({
    CalendarRepeat repeat,
    int interval,
    List<int> weekdays,
    CalendarMonthlyBy monthlyBy,
  })
  _parseRepeatFromJson(Map<String, dynamic> json) {
    const unknown = (
      repeat: CalendarRepeat.unknown,
      interval: 1,
      weekdays: <int>[],
      monthlyBy: CalendarMonthlyBy.date,
    );
    final rawRepeat = json['repeat'];
    if (rawRepeat != null && rawRepeat is! String) return unknown;
    final repeat = repeatFromWire(rawRepeat as String?);
    if (repeat == CalendarRepeat.unknown) return unknown;
    if (repeat == CalendarRepeat.none) {
      return (
        repeat: CalendarRepeat.none,
        interval: 1,
        weekdays: const <int>[],
        monthlyBy: CalendarMonthlyBy.date,
      );
    }

    final rawInterval = json['repeatInterval'];
    final int interval;
    if (rawInterval == null || rawInterval == 0) {
      interval = 1;
    } else if (rawInterval is int &&
        rawInterval >= 1 &&
        rawInterval <= CalendarEventDraft.maxRepeatInterval) {
      interval = rawInterval;
    } else {
      return unknown;
    }

    final rawWeekdays = json['repeatWeekdays'];
    final weekdays = <int>[];
    if (rawWeekdays != null) {
      if (rawWeekdays is! List) return unknown;
      if (rawWeekdays.isNotEmpty && repeat != CalendarRepeat.weekly) {
        return unknown;
      }
      for (final raw in rawWeekdays) {
        if (raw is! String) return unknown;
        final wd = weekdayFromWire(raw);
        if (wd == null) return unknown;
        weekdays.add(wd);
      }
    }

    final rawMonthlyBy = json['repeatMonthlyBy'];
    if (rawMonthlyBy != null && rawMonthlyBy is! String) return unknown;
    final monthlyBy = monthlyByFromWire(rawMonthlyBy as String?);
    if (monthlyBy == null) return unknown;
    if (monthlyBy != CalendarMonthlyBy.date &&
        repeat != CalendarRepeat.monthly) {
      return unknown;
    }

    return (
      repeat: repeat,
      interval: interval,
      weekdays: CalendarEventDraft.canonicalWeekdays(weekdays),
      monthlyBy: monthlyBy,
    );
  }

  /// The body of a create or update for [draft]: local times sent as UTC, and
  /// an all-day draft's dates, like a series' last date, as midnight UTC.
  static Map<String, dynamic> requestBody(
    CalendarEventDraft draft, {
    String timeZone = '',
    List<DateTime> excludedStarts = const [],
  }) {
    if (draft.repeat == CalendarRepeat.unknown) {
      throw StateError('Cannot serialize an event with an unknown repeat.');
    }
    String date(DateTime local) =>
        DateTime.utc(local.year, local.month, local.day).toIso8601String();
    String wire(DateTime local) =>
        draft.allDay ? date(local) : local.toUtc().toIso8601String();
    final until = draft.savedRepeatUntil;
    final weekdays = draft.savedRepeatWeekdays;
    final monthlyBy = draft.savedRepeatMonthlyBy;
    final start = draft.savedStart;
    final end = draft.savedEnd;
    return {
      'title': draft.savedTitle,
      'notes': draft.notes,
      'location': draft.location.trim(),
      'start': wire(start),
      'end': wire(end),
      'allDay': draft.allDay,
      'timeZone': timeZone,
      if (draft.kind.isSpecial) 'kind': kindToWire(draft.kind),
      'repeat': draft.repeat.name,
      'repeatInterval': draft.savedRepeatInterval,
      if (weekdays.isNotEmpty)
        'repeatWeekdays': [for (final wd in weekdays) weekdayToWire(wd)],
      if (monthlyBy != CalendarMonthlyBy.date)
        'repeatMonthlyBy': monthlyByToWire(monthlyBy),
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
      'private': draft.isPrivate,
    };
  }

  /// Serializes this stored UTC event directly as a create or update request
  /// body without re-interpreting its instants through the local device clock
  /// (#4890, #5484).
  Map<String, dynamic> toSyncRequestBody({
    String? clientUid,
    int? expectedSyncVersion,
    bool includeOwnership = true,
  }) {
    if (repeat == CalendarRepeat.unknown) {
      throw StateError('Cannot serialize an event with an unknown repeat.');
    }
    String utcDate(DateTime utc) =>
        DateTime.utc(utc.year, utc.month, utc.day).toIso8601String();
    final repeats = repeat != CalendarRepeat.none;
    final weekdays = repeat == CalendarRepeat.weekly
        ? CalendarEventDraft.canonicalWeekdays(repeatWeekdays)
        : const <int>[];
    final monthlyBy = repeat == CalendarRepeat.monthly
        ? repeatMonthlyBy
        : CalendarMonthlyBy.date;
    final until = repeats ? repeatUntil : null;
    return {
      'title': title.trim(),
      'notes': notes,
      'location': location.trim(),
      'start': allDay ? utcDate(start) : start.toUtc().toIso8601String(),
      'end': allDay ? utcDate(end) : end.toUtc().toIso8601String(),
      'allDay': allDay,
      'timeZone': allDay ? '' : timeZone,
      if (kind.isSpecial) 'kind': kindToWire(kind),
      'repeat': repeat.name,
      'repeatInterval': repeats
          ? repeatInterval.clamp(1, CalendarEventDraft.maxRepeatInterval)
          : 1,
      if (weekdays.isNotEmpty)
        'repeatWeekdays': [for (final wd in weekdays) weekdayToWire(wd)],
      if (monthlyBy != CalendarMonthlyBy.date)
        'repeatMonthlyBy': monthlyByToWire(monthlyBy),
      'repeatUntil': until == null ? null : utcDate(until),
      if (repeats && excludedStarts.isNotEmpty)
        'excludedStarts': [
          for (final ex in excludedStarts)
            allDay ? utcDate(ex) : ex.toUtc().toIso8601String(),
        ],
      'reminderMinutes': reminderMinutes,
      'colorIndex': autoColor ? null : colorIndex,
      if (includeOwnership) ...{
        'people': household ? const <String>[] : people,
        'household': household,
        'private': isPrivate,
      },
      if (clientUid != null && clientUid.trim().isNotEmpty)
        'clientUid': clientUid.trim(),
      'expectedSyncVersion': ?expectedSyncVersion,
    };
  }
}
