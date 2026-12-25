import 'package:quark/services/phone_calendar_stub.dart'
    if (dart.library.io) 'package:quark/services/phone_calendar_io.dart';

/// Whether the phone lets the app reach its calendar (#4890).
enum PhoneCalendarAccess {
  /// The app can read and change events.
  allowed,

  /// An iPhone that lets the app add events but not read them, which two-way
  /// sync cannot work with.
  writeOnly,

  /// The person said no, or the phone forbids it. Only the phone's settings
  /// can change that.
  denied,

  /// The phone has not asked the person yet.
  notAsked,
}

/// Where the phone keeps a calendar (#4890).
enum PhoneCalendarStore {
  /// On the phone only.
  device,

  /// In an account the phone copies elsewhere, such as iCloud. Private events
  /// never go to a calendar kept here.
  cloud,
}

/// The one calendar on the phone that belongs to Quark (#4890).
class PhoneCalendarRef {
  /// Creates the reference to the calendar [id], kept in [store].
  const PhoneCalendarRef({required this.id, required this.store});

  /// The phone's own identifier for the calendar.
  final String id;

  /// Where the phone keeps it.
  final PhoneCalendarStore store;
}

/// Thrown by [PhoneCalendar.createCalendar] on an iPhone that keeps every
/// calendar in iCloud, when the caller did not allow a calendar there.
class PhoneCalendarNeedsCloud implements Exception {
  /// Creates the exception.
  const PhoneCalendarNeedsCloud();
}

/// How often a [PhoneCalendarRepeat] repeats.
enum PhoneCalendarFrequency {
  /// Every [PhoneCalendarRepeat.interval] days.
  daily,

  /// Every [PhoneCalendarRepeat.interval] weeks.
  weekly,

  /// Every [PhoneCalendarRepeat.interval] months.
  monthly,

  /// Every [PhoneCalendarRepeat.interval] years.
  yearly,
}

/// A phone event's repeat rule, as the phone states it (#4890). It carries
/// what the phone's rule says and no more: whether Quark can keep the rule is
/// for the sync engine to decide, against the event's start.
class PhoneCalendarRepeat {
  /// Creates the rule.
  const PhoneCalendarRepeat({
    required this.frequency,
    this.interval = 1,
    this.weekdays = const [],
    this.weekOrdinal,
    this.monthDays = const [],
    this.months = const [],
    this.until,
    this.supported = true,
  });

  /// How often it repeats.
  final PhoneCalendarFrequency frequency;

  /// How many periods pass between occurrences, 1 or more.
  final int interval;

  /// The weekdays it falls on (`DateTime.monday`..`DateTime.sunday`), in
  /// order; empty when the rule names none.
  final List<int> weekdays;

  /// Which of [weekdays] in the month: 1 to 5 from the start, or negative
  /// from the end (-1 is the last). Null when the rule names every one.
  final int? weekOrdinal;

  /// The days of the month it falls on; empty when the rule names none.
  final List<int> monthDays;

  /// The months it falls in, 1 to 12; empty when the rule names none.
  final List<int> months;

  /// The last moment an occurrence may start, in UTC; null repeats forever.
  final DateTime? until;

  /// False when the phone's rule says something the other fields cannot hold,
  /// such as a number of times to repeat or more than one rule. Such a rule is
  /// never written back to the phone.
  final bool supported;
}

/// One event in the phone's Quark calendar (#4890): a one-off event, a
/// repeating series, or one occurrence of a series that was changed on its
/// own (an exception, with [originalId] and [originalStart]).
///
/// An all-day event's [start] is midnight UTC on its first day and its [end]
/// midnight UTC after its last day, standing for those dates wherever the
/// phone is. Every other time is the instant itself, in UTC.
class PhoneCalendarEvent {
  /// Creates the event.
  const PhoneCalendarEvent({
    this.id,
    this.syncId,
    required this.title,
    this.location = '',
    this.notes = '',
    required this.start,
    required this.end,
    this.allDay = false,
    this.timeZone = '',
    this.repeat,
    this.excludedStarts = const [],
    this.reminderMinutes,
    this.originalId,
    this.originalStart,
    this.canceled = false,
    this.dirty = false,
    this.deleted = false,
    this.modified,
    this.occurrenceStarts,
  });

  /// The phone's identifier for the event; null for one not saved yet. On an
  /// iPhone an exception can share its series's id, so an exception is known
  /// by [originalId] and [originalStart].
  final String? id;

  /// The caller's own name for the event, kept with it on Android, where an
  /// event that has one is marked [deleted] when the person deletes it and an
  /// event without one simply disappears. An iPhone keeps none: it is always
  /// null there, and a deleted event is one that is no longer listed.
  final String? syncId;

  /// The event's title.
  final String title;

  /// Where it happens; empty when not set.
  final String location;

  /// The person's notes; empty when not set.
  final String notes;

  /// When it starts; a series's first occurrence.
  final DateTime start;

  /// When it ends; a series's first occurrence.
  final DateTime end;

  /// Whether it lasts whole days.
  final bool allDay;

  /// The IANA zone its times are kept in; empty for an all-day event or when
  /// the phone names none.
  final String timeZone;

  /// How it repeats; null for a one-off event or an exception.
  final PhoneCalendarRepeat? repeat;

  /// The starts of a series's occurrences that were removed. Android states
  /// them. An iPhone does not, so there this is empty when read and
  /// [occurrenceStarts] says which occurrences are left.
  final List<DateTime> excludedStarts;

  /// How many minutes before [start] the phone alerts; null for no alert.
  final int? reminderMinutes;

  /// For an exception, the id of the series it belongs to.
  final String? originalId;

  /// For an exception, when the occurrence it replaces would have started.
  final DateTime? originalStart;

  /// For an exception, whether the occurrence was removed, not changed.
  final bool canceled;

  /// Android: changed on the phone since [PhoneCalendar.acknowledge] last
  /// named it. Always false on an iPhone, which has [modified] instead.
  final bool dirty;

  /// Android: deleted on the phone, and kept as a row until
  /// [PhoneCalendar.acknowledge] names it. Always false on an iPhone.
  final bool deleted;

  /// iPhone: when the event last changed. Null on Android.
  final DateTime? modified;

  /// iPhone: for a series, the starts of the occurrences the phone still has
  /// inside the window [PhoneCalendar.events] was asked for, exceptions left
  /// out. Null on Android and for a one-off event.
  final List<DateTime>? occurrenceStarts;
}

/// The phone's own calendar app, as far as Quark's one calendar in it
/// (#4890): `PhoneCalendarChannel.kt` on Android (CalendarContract, a
/// calendar that stays on the phone) and `PhoneCalendarChannel.swift` on iOS
/// (EventKit). Every call names the calendar Quark made and touches nothing
/// outside it; the person's other calendars are never read.
///
/// This is only the bridge. Deciding what to sync and which side wins lives
/// in Dart, which takes a [PhoneCalendar] so a test can pass a fake.
///
/// Web and desktop have no such calendar: [isSupported] is false there,
/// [access] is [PhoneCalendarAccess.denied], and the other calls throw
/// [UnsupportedError].
abstract interface class PhoneCalendar {
  /// The phone this app runs on.
  static PhoneCalendar get platform => phoneCalendarPlatform();

  /// Whether this platform has a phone calendar: iOS and Android.
  bool get isSupported;

  /// Whether the phone lets the app reach its calendar now, without asking.
  Future<PhoneCalendarAccess> access();

  /// Asks the person to let the app reach the calendar, the first time; after
  /// that the phone answers without asking again.
  Future<PhoneCalendarAccess> requestAccess();

  /// The Quark calendar [id], or null when it is no longer on the phone.
  Future<PhoneCalendarRef?> calendar(String id);

  /// Makes the Quark calendar, shown as [title], on the phone itself. An
  /// iPhone that keeps every calendar in iCloud throws
  /// [PhoneCalendarNeedsCloud] unless [allowCloud] is set, and with it makes
  /// the calendar in iCloud.
  Future<PhoneCalendarRef> createCalendar({
    required String title,
    bool allowCloud = false,
  });

  /// Removes the Quark calendar [id] and every event in it from the phone.
  Future<void> deleteCalendar(String id);

  /// The events in the calendar [calendarId]. An iPhone lists what happens
  /// between [from] and [to], at most four years apart; Android lists every
  /// event, deleted ones included.
  Future<List<PhoneCalendarEvent>> events(
    String calendarId, {
    required DateTime from,
    required DateTime to,
  });

  /// Saves [event] in the calendar [calendarId] and returns its id: a new
  /// event when its id is null, otherwise the one it names, replaced whole.
  /// A series is left with exactly its [PhoneCalendarEvent.excludedStarts]
  /// removed on Android; an iPhone removes those and brings none back. An
  /// exception can be changed but not made here. The save does not count as a
  /// change on the phone: the event is not [PhoneCalendarEvent.dirty] after.
  Future<String> saveEvent(String calendarId, PhoneCalendarEvent event);

  /// Removes [event] from the calendar [calendarId] for good: the whole
  /// series when it is one, and only that occurrence when it is an exception.
  /// Removing one that is already gone does nothing.
  Future<void> deleteEvent(String calendarId, PhoneCalendarEvent event);

  /// Tells the phone the changes to the events [ids] have been taken: on
  /// Android they stop being [PhoneCalendarEvent.dirty] and the
  /// [PhoneCalendarEvent.deleted] ones go for good. Nothing to do on iOS.
  Future<void> acknowledge(String calendarId, List<String> ids);

  /// Fires when a calendar on the phone changes while the app runs,
  /// including through the app's own saves. It does not say what changed.
  Stream<void> get changes;
}
