import 'dart:convert';
import 'dart:typed_data';

import 'package:quark/models/calendar_event.dart';
import 'package:quark/models/calendar_holiday.dart';
import 'package:quark/models/calendar_link.dart';
import 'package:quark/models/calendar_move.dart';
import 'package:quark/models/calendar_person.dart';
import 'package:quark/models/calendar_search_result.dart';
import 'package:quark/models/calendar_sync_delta.dart';
import 'package:quark/models/deleted_calendar_event.dart';
import 'package:quark/models/followed_calendar.dart';
import 'package:quark/models/ical_import_result.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/local_time_zone.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Calls `/api/v1/calendar/events`: the household calendar's events, listed by
/// range, created, updated, moved and deleted (#1144, #3215), and
/// `/api/v1/calendar/ical`: the subscription link other calendar apps poll, the
/// same feed as a one-time download, and the .ics import (#1151), and
/// `/api/v1/calendar/followed`: the calendars the household follows from a
/// link (#4882, #4885).
class CalendarService with AuthenticatedService {
  static final CalendarService _instance = CalendarService._();
  CalendarService._();
  static CalendarService get instance => _instance;

  /// api: none
  static Uri _apiUri(String path) =>
      apiBaseUri.replace(path: '$apiBasePath$path');

  /// Fetches the initial full in-scope household calendar snapshot or the
  /// incremental delta since [cursor] for two-way phone calendar sync
  /// (#4890, #5484).
  ///
  /// Omit [cursor] (and [sinceSyncVersion]) on the first sync; pass the
  /// previous [CalendarSyncDelta.cursor] on subsequent syncs.
  ///
  /// api: GET /api/v1/calendar/sync
  static Future<CalendarSyncDelta> fetchSyncDelta({
    String? cursor,
    int? sinceSyncVersion,
    bool includeEveryone = false,
    bool includePrivate = false,
  }) async {
    final query = <String, String>{
      if (cursor != null && cursor.isNotEmpty)
        'cursor': cursor
      else if (sinceSyncVersion != null)
        'sinceSyncVersion': '$sinceSyncVersion',
      'includeEveryone': '$includeEveryone',
      'includePrivate': '$includePrivate',
    };
    final uri = _apiUri('/calendar/sync').replace(queryParameters: query);
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'sync calendar events');
    }
    return CalendarSyncDelta.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// The events with an occurrence that may fall in [from, to): one-off events
  /// overlapping it, and every repeating series that starts before [to].
  ///
  /// api: GET /api/v1/calendar/events
  static Future<List<CalendarEvent>> listEvents(
    DateTime from,
    DateTime to,
  ) async {
    final uri = _apiUri('/calendar/events').replace(
      queryParameters: {
        'from': from.toUtc().toIso8601String(),
        'to': to.toUtc().toIso8601String(),
      },
    );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load calendar events');
    }
    final data = json.decode(response.body) as Map<String, dynamic>;
    return (data['events'] as List<dynamic>? ?? const [])
        .map((e) => CalendarEvent.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Event [id] as it stands: a repeating one's whole series. A 404 when it
  /// was deleted, or is someone else's private event.
  ///
  /// api: GET /api/v1/calendar/events/{id}
  static Future<CalendarEvent> getEvent(int id) async {
    final response = await instance.authenticatedGet(
      _apiUri('/calendar/events/$id'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load the event');
    }
    return CalendarEvent.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Searches the household calendar and every followed calendar for events
  /// whose title, location or notes contain [query], ignoring case (#4825),
  /// plus matching enabled public holidays (#4887).
  ///
  /// api: GET /api/v1/calendar/events/search
  static Future<CalendarSearchResponse> searchCalendar(String query) async {
    final uri = _apiUri(
      '/calendar/events/search',
    ).replace(queryParameters: {'q': query.trim()});
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'search the calendar');
    }
    final data = json.decode(response.body) as Map<String, dynamic>;
    final results = (data['results'] as List<dynamic>? ?? const [])
        .map((r) => CalendarSearchResult.fromJson(r as Map<String, dynamic>))
        .toList();
    final holidays = (data['holidays'] as List<dynamic>? ?? const [])
        .map(
          (h) =>
              CalendarHolidaySearchResult.fromJson(h as Map<String, dynamic>),
        )
        .toList();
    return CalendarSearchResponse(results: results, holidays: holidays);
  }

  /// Searches the household calendar and every followed calendar for events
  /// whose title, location or notes contain [query], ignoring case (#4825).
  ///
  /// api: GET /api/v1/calendar/events/search
  static Future<List<CalendarSearchResult>> searchEvents(String query) async =>
      (await searchCalendar(query)).results;

  /// The supported public holiday countries, regional subdivisions, and
  /// bundled year range (#4887).
  ///
  /// api: GET /api/v1/calendar/holidays/catalog
  static Future<CalendarHolidayCatalog> holidayCatalog() async {
    final response = await instance.authenticatedGet(
      _apiUri('/calendar/holidays/catalog'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load public holidays');
    }
    return CalendarHolidayCatalog.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Read-only public holidays for the household's enabled countries and
  /// regions in `[from, to)` (#4887). Sends plain `YYYY-MM-DD` calendar dates
  /// so time zones never shift a holiday off its date.
  ///
  /// api: GET /api/v1/calendar/holidays
  static Future<List<CalendarHoliday>> listHolidays(
    DateTime from,
    DateTime to,
  ) async {
    final uri = _apiUri('/calendar/holidays').replace(
      queryParameters: {
        'from': CalendarDates.key(from),
        'to': CalendarDates.key(to),
      },
    );
    final response = await instance.authenticatedGet(uri);
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load public holidays');
    }
    final data = json.decode(response.body) as Map<String, dynamic>;
    return (data['holidays'] as List<dynamic>? ?? const [])
        .map((h) => CalendarHoliday.fromJson(h as Map<String, dynamic>))
        .toList();
  }

  /// Creates a new household calendar event from [draft], with an optional
  /// idempotency [clientUid] for offline mobile retries (#4890, #5484).
  ///
  /// api: POST /api/v1/calendar/events
  static Future<CalendarEvent> createEvent(
    CalendarEventDraft draft, {
    List<DateTime> excludedStarts = const [],
    String? clientUid,
  }) => saveEvent(draft, excludedStarts: excludedStarts, clientUid: clientUid);

  /// Replaces event [id]'s fields from [draft], guarding against concurrent
  /// edits with [expectedSyncVersion] when provided (#4890, #5484).
  ///
  /// Throws [CalendarSyncConflictException] when the server responds `409`.
  ///
  /// api: PUT /api/v1/calendar/events/{id}
  static Future<CalendarEvent> updateEvent(
    int id,
    CalendarEventDraft draft, {
    List<DateTime> excludedStarts = const [],
    int? expectedSyncVersion,
  }) => saveEvent(
    draft,
    id: id,
    excludedStarts: excludedStarts,
    expectedSyncVersion: expectedSyncVersion,
  );

  /// Saves [draft]: creates an event, or with [id] replaces that event's
  /// fields (every occurrence of a repeating one).
  ///
  /// When [clientUid] is provided on create, a deduplicated retry returning
  /// `200 OK` succeeds alongside `201 Created`. When [expectedSyncVersion] is
  /// provided on update, a `409 Conflict` throws
  /// [CalendarSyncConflictException] (#4890, #5484).
  ///
  /// api: POST /api/v1/calendar/events
  /// api: PUT /api/v1/calendar/events/{id}
  static Future<CalendarEvent> saveEvent(
    CalendarEventDraft draft, {
    int? id,
    List<DateTime> excludedStarts = const [],
    String? clientUid,
    int? expectedSyncVersion,
  }) async {
    final payload = CalendarEvent.requestBody(
      draft,
      timeZone: await localTimeZoneName(),
      excludedStarts: excludedStarts,
    );
    if (id == null && clientUid != null && clientUid.trim().isNotEmpty) {
      payload['clientUid'] = clientUid.trim();
    }
    if (id != null && expectedSyncVersion != null) {
      payload['expectedSyncVersion'] = expectedSyncVersion;
    }
    final body = json.encode(payload);
    const headers = {'Content-Type': 'application/json'};
    final response = id == null
        ? await instance.authenticatedPost(
            _apiUri('/calendar/events'),
            headers: headers,
            body: body,
          )
        : await instance.authenticatedPut(
            _apiUri('/calendar/events/$id'),
            headers: headers,
            body: body,
          );
    if (response.statusCode == 409) {
      throw CalendarSyncConflictException.fromResponseBody(response.body);
    }
    final ok = id == null
        ? (response.statusCode == 201 || response.statusCode == 200)
        : response.statusCode == 200;
    if (!ok) {
      throw ApiException(response.statusCode, 'save calendar event');
    }
    return CalendarEvent.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Creates a synced UTC [CalendarEvent] directly without local-clock
  /// conversion, using optional [clientUid] for idempotent retries (#5484).
  ///
  /// api: POST /api/v1/calendar/events
  static Future<CalendarEvent> createSyncedEvent(
    CalendarEvent event, {
    String? clientUid,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/calendar/events'),
      headers: const {'Content-Type': 'application/json'},
      body: json.encode(event.toSyncRequestBody(clientUid: clientUid)),
    );
    if (response.statusCode == 409) {
      throw CalendarSyncConflictException.fromResponseBody(response.body);
    }
    if (response.statusCode != 201 && response.statusCode != 200) {
      throw ApiException(response.statusCode, 'save calendar event');
    }
    return CalendarEvent.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Updates synced UTC [event] directly without local-clock conversion,
  /// checking [expectedSyncVersion] when provided (#5484).
  ///
  /// Throws [CalendarSyncConflictException] on `409 Conflict`.
  ///
  /// api: PUT /api/v1/calendar/events/{id}
  static Future<CalendarEvent> updateSyncedEvent(
    CalendarEvent event, {
    int? expectedSyncVersion,
  }) async {
    final response = await instance.authenticatedPut(
      _apiUri('/calendar/events/${event.id}'),
      headers: const {'Content-Type': 'application/json'},
      body: json.encode(
        event.toSyncRequestBody(expectedSyncVersion: expectedSyncVersion),
      ),
    );
    if (response.statusCode == 409) {
      throw CalendarSyncConflictException.fromResponseBody(response.body);
    }
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'save calendar event');
    }
    return CalendarEvent.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Updates a single occurrence or following occurrences of series [id] from a
  /// synced UTC [replacement] event, checking [expectedSyncVersion] when
  /// provided (#5484).
  ///
  /// api: PUT /api/v1/calendar/events/{id}/occurrence
  static Future<CalendarOccurrenceChange> updateSyncedEventOccurrence({
    required int id,
    required CalendarSeriesScope scope,
    required DateTime occurrenceStart,
    required CalendarEvent replacement,
    bool occurrenceAllDay = false,
    int? expectedSyncVersion,
  }) async {
    final uri = _apiUri('/calendar/events/$id/occurrence').replace(
      queryParameters: {
        'scope': scope.name,
        'occurrenceStart': _occurrenceStartWire(
          occurrenceStart,
          allDay: occurrenceAllDay,
        ),
      },
    );
    final response = await instance.authenticatedPut(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: json.encode(
        replacement.toSyncRequestBody(expectedSyncVersion: expectedSyncVersion),
      ),
    );
    if (response.statusCode == 409) {
      throw CalendarSyncConflictException.fromResponseBody(response.body);
    }
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'save calendar event');
    }
    return CalendarOccurrenceChange.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Moves event [id]. [occurrenceStart] is the start of the occurrence that
  /// moved, and [start] and [end] are where it was dropped, all on the local
  /// clock. [scope] says whether that one, that one and every one after it,
  /// or the whole series moves.
  ///
  /// api: POST /api/v1/calendar/events/{id}/move
  static Future<CalendarMoveResult> moveEvent({
    required int id,
    required CalendarMoveScope scope,
    required DateTime occurrenceStart,
    required DateTime start,
    required DateTime end,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/calendar/events/$id/move'),
      headers: const {'Content-Type': 'application/json'},
      body: json.encode({
        'scope': scope.name,
        'occurrenceStart': occurrenceStart.toUtc().toIso8601String(),
        'start': start.toUtc().toIso8601String(),
        'end': end.toUtc().toIso8601String(),
      }),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'move calendar event');
    }
    final data = json.decode(response.body) as Map<String, dynamic>;
    final created = data['created'];
    return CalendarMoveResult(
      series: CalendarEvent.fromJson(data['series'] as Map<String, dynamic>),
      created: created is Map<String, dynamic>
          ? CalendarEvent.fromJson(created)
          : null,
    );
  }

  /// Deletes event [id], every occurrence of it included.
  ///
  /// When [expectedSyncVersion] is provided, passes it to the server and throws
  /// [CalendarSyncConflictException] if the server answers `409` (#5484).
  ///
  /// api: DELETE /api/v1/calendar/events/{id}
  static Future<void> deleteEvent(int id, {int? expectedSyncVersion}) async {
    final base = _apiUri('/calendar/events/$id');
    final uri = expectedSyncVersion == null
        ? base
        : base.replace(
            queryParameters: {'expectedSyncVersion': '$expectedSyncVersion'},
          );
    final response = await instance.authenticatedDelete(uri);
    if (response.statusCode == 409) {
      throw CalendarSyncConflictException.fromResponseBody(response.body);
    }
    if (response.statusCode != 204) {
      throw ApiException(response.statusCode, 'delete calendar event');
    }
  }

  /// Formats [occurrenceStart] for the `occurrenceStart` query parameter:
  /// midnight UTC for an all-day series, UTC to the second for a timed one.
  static String _occurrenceStartWire(
    DateTime occurrenceStart, {
    required bool allDay,
  }) {
    if (allDay) {
      return DateTime.utc(
        occurrenceStart.year,
        occurrenceStart.month,
        occurrenceStart.day,
      ).toIso8601String();
    }
    final utc = occurrenceStart.toUtc();
    return DateTime.utc(
      utc.year,
      utc.month,
      utc.day,
      utc.hour,
      utc.minute,
      utc.second,
    ).toIso8601String();
  }

  /// Updates event [id] with recurrence [scope] at [occurrenceStart] (#4816).
  ///
  /// [occurrenceAllDay] is whether the stored series is all-day, which decides
  /// how [occurrenceStart] is encoded even when [draft] switches all-day on or
  /// off.
  ///
  /// api: PUT /api/v1/calendar/events/{id}/occurrence
  static Future<CalendarOccurrenceChange> updateEventOccurrence({
    required int id,
    required CalendarSeriesScope scope,
    required DateTime occurrenceStart,
    required CalendarEventDraft draft,
    bool occurrenceAllDay = false,
    List<DateTime> excludedStarts = const [],
    int? expectedSyncVersion,
  }) async {
    final uri = _apiUri('/calendar/events/$id/occurrence').replace(
      queryParameters: {
        'scope': scope.name,
        'occurrenceStart': _occurrenceStartWire(
          occurrenceStart,
          allDay: occurrenceAllDay,
        ),
      },
    );
    final payload = CalendarEvent.requestBody(
      draft,
      timeZone: await localTimeZoneName(),
      excludedStarts: excludedStarts,
    );
    if (expectedSyncVersion != null) {
      payload['expectedSyncVersion'] = expectedSyncVersion;
    }
    final body = json.encode(payload);
    final response = await instance.authenticatedPut(
      uri,
      headers: const {'Content-Type': 'application/json'},
      body: body,
    );
    if (response.statusCode == 409) {
      throw CalendarSyncConflictException.fromResponseBody(response.body);
    }
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'save calendar event');
    }
    return CalendarOccurrenceChange.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Deletes event [id] with recurrence [scope] at [occurrenceStart] (#4816).
  ///
  /// [occurrenceAllDay] is whether the stored series is all-day.
  ///
  /// api: DELETE /api/v1/calendar/events/{id}/occurrence
  static Future<CalendarOccurrenceChange> deleteEventOccurrence({
    required int id,
    required CalendarSeriesScope scope,
    required DateTime occurrenceStart,
    bool occurrenceAllDay = false,
    int? expectedSyncVersion,
  }) async {
    final uri = _apiUri('/calendar/events/$id/occurrence').replace(
      queryParameters: {
        'scope': scope.name,
        'occurrenceStart': _occurrenceStartWire(
          occurrenceStart,
          allDay: occurrenceAllDay,
        ),
        if (expectedSyncVersion != null)
          'expectedSyncVersion': '$expectedSyncVersion',
      },
    );
    final response = await instance.authenticatedDelete(uri);
    if (response.statusCode == 409) {
      throw CalendarSyncConflictException.fromResponseBody(response.body);
    }
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'delete calendar event');
    }
    return CalendarOccurrenceChange.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Soft-deleted calendar events kept for the 30-day recovery window, newest
  /// deleted first (#4828).
  ///
  /// api: GET /api/v1/calendar/events/deleted
  static Future<List<DeletedCalendarEvent>> listDeletedEvents() async {
    final response = await instance.authenticatedGet(
      _apiUri('/calendar/events/deleted'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load recently deleted events');
    }
    final data = json.decode(response.body) as Map<String, dynamic>;
    return (data['events'] as List<dynamic>? ?? const [])
        .map((e) => DeletedCalendarEvent.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Restores soft-deleted event [id] exactly as it was (#4828).
  ///
  /// api: POST /api/v1/calendar/events/{id}/restore
  static Future<CalendarEvent> restoreEvent(int id) async {
    final response = await instance.authenticatedPost(
      _apiUri('/calendar/events/$id/restore'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'restore calendar event');
    }
    return CalendarEvent.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// The state of the link Apple Calendar, Google Calendar or Thunderbird
  /// subscribes to (#4872). It never carries the link itself.
  ///
  /// api: GET /api/v1/calendar/ical/link
  static Future<CalendarLink> calendarLink() async {
    final response = await instance.authenticatedGet(
      _apiUri('/calendar/ical/link'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load the calendar link');
    }
    return CalendarLink.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Makes a new calendar link, which stops the old one at once, and returns
  /// it with its [CalendarLink.url]: the only time it can be shown.
  ///
  /// api: POST /api/v1/calendar/ical/link
  static Future<CalendarLink> makeCalendarLink() async {
    final response = await instance.authenticatedPost(
      _apiUri('/calendar/ical/link'),
    );
    if (response.statusCode != 201) {
      throw ApiException(response.statusCode, 'make a calendar link');
    }
    return CalendarLink.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Turns off the calendar link; apps that used it stop getting updates.
  ///
  /// api: DELETE /api/v1/calendar/ical/link
  static Future<void> turnOffCalendarLink() async {
    final response = await instance.authenticatedDelete(
      _apiUri('/calendar/ical/link'),
    );
    if (response.statusCode != 204) {
      throw ApiException(response.statusCode, 'turn off the calendar link');
    }
  }

  /// The calendar as one .ics file, for a one-time import into an app that
  /// cannot reach the Quark. Small: it holds what the household typed in.
  ///
  /// api: GET /api/v1/calendar/ical
  static Future<Uint8List> downloadICal() async {
    final response = await instance.authenticatedGet(_apiUri('/calendar/ical'));
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'download the calendar');
    }
    return response.bodyBytes;
  }

  /// Imports the events in the iCalendar file [bytes]: an event already on
  /// the calendar is updated to the file's copy, one the file cancels is
  /// removed, and the ones the calendar cannot hold are left out and come
  /// back counted by reason, some of them named (#4880).
  ///
  /// api: POST /api/v1/calendar/ical
  static Future<ICalImportResult> importICal(Uint8List bytes) async {
    final response = await instance.authenticatedPost(
      _apiUri('/calendar/ical'),
      headers: const {'Content-Type': 'text/calendar'},
      body: bytes,
    );
    // A 400 says the file is not an iCalendar; a 5xx carries a Go error's
    // text, so only client errors reach the user in the Quark's words.
    throwUnlessOk(response, 'import the calendar', clientErrorsOnly: true);
    return ICalImportResult.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// The calendars the household follows, by name.
  ///
  /// api: GET /api/v1/calendar/followed
  static Future<List<FollowedCalendar>> listFollowed() async {
    final response = await instance.authenticatedGet(
      _apiUri('/calendar/followed'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load followed calendars');
    }
    final data = json.decode(response.body) as Map<String, dynamic>;
    return (data['calendars'] as List<dynamic>? ?? const [])
        .map((c) => FollowedCalendar.fromJson(c as Map<String, dynamic>))
        .toList();
  }

  /// Follows the calendar at [link], called [name] or, when that is empty,
  /// by its own name. The Quark reads it once first; a refusal is a
  /// [FollowCalendarRefused] saying why.
  ///
  /// api: POST /api/v1/calendar/followed
  static Future<FollowedCalendar> follow(
    String link,
    String name, {
    int colorIndex = 0,
  }) async {
    final response = await instance.authenticatedPost(
      _apiUri('/calendar/followed'),
      headers: const {'Content-Type': 'application/json'},
      body: json.encode({'url': link, 'name': name, 'colorIndex': colorIndex}),
    );
    if (response.statusCode != 201) {
      final text = serverErrorText(response.body);
      final reason = followRefusalOf(
        response.statusCode,
        text is String ? text : null,
      );
      if (reason != null) {
        throw FollowCalendarRefused(
          response.statusCode,
          reason,
          'follow a calendar',
        );
      }
      throw ApiException(response.statusCode, 'follow a calendar');
    }
    return FollowedCalendar.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Which refusal the Quark's [status] and `error` [text] for a follow
  /// stand for, or null for one it has no words for. The Quark's sentences
  /// come from `internal/calendar/followed.go` and `internal/feeds/feeds.go`;
  /// a Quark that rewords one falls back to the status alone.
  static FollowRefusal? followRefusalOf(int status, String? text) {
    if (status == 409) {
      return (text ?? '').contains('at most')
          ? FollowRefusal.tooMany
          : FollowRefusal.alreadyFollowed;
    }
    if (status != 400 || text == null) return null;
    if (text.contains('not a calendar')) return FollowRefusal.notACalendar;
    if (text.contains('not allowed')) return FollowRefusal.homeNetwork;
    if (text.contains('not a valid')) return FollowRefusal.notALink;
    if (text.contains('larger than')) return FollowRefusal.tooLarge;
    if (text.contains('could not') || text.contains('server answered')) {
      return FollowRefusal.unreachable;
    }
    return null;
  }

  /// The household's active accounts with each one's calendar color
  /// (#4838), by username. Any signed-in account may list them.
  ///
  /// api: GET /api/v1/calendar/people
  static Future<List<CalendarPerson>> listPeople() async {
    final response = await instance.authenticatedGet(
      _apiUri('/calendar/people'),
    );
    if (response.statusCode != 200) {
      throw ApiException(response.statusCode, 'load calendar people');
    }
    final data = json.decode(response.body) as Map<String, dynamic>;
    return (data['people'] as List<dynamic>? ?? const [])
        .map((p) => CalendarPerson.fromJson(p as Map<String, dynamic>))
        .toList();
  }

  /// Sets [username]'s calendar color to [colorIndex] (#4838): the caller's
  /// own, or, for an admin, anyone's.
  ///
  /// api: PUT /api/v1/calendar/people/{username}/color
  static Future<CalendarPerson> setPersonColor(
    String username,
    int colorIndex,
  ) async {
    final response = await instance.authenticatedPut(
      _apiUri('/calendar/people/${Uri.encodeComponent(username)}/color'),
      headers: const {'Content-Type': 'application/json'},
      body: json.encode({'colorIndex': colorIndex}),
    );
    throwUnlessOk(response, 'set a calendar color', serverText: false);
    return CalendarPerson.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Renames followed calendar [id] to [name] or recolors it to
  /// [colorIndex]; a null one keeps its value.
  ///
  /// api: PATCH /api/v1/calendar/followed/{id}
  static Future<FollowedCalendar> updateFollowed(
    int id, {
    String? name,
    int? colorIndex,
  }) async {
    final response = await instance.authenticatedPatch(
      _apiUri('/calendar/followed/$id'),
      headers: const {'Content-Type': 'application/json'},
      body: json.encode({'name': ?name, 'colorIndex': ?colorIndex}),
    );
    throwUnlessOk(response, 'update a followed calendar', serverText: false);
    return FollowedCalendar.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  /// Stops following calendar [id]; the Quark removes its events.
  ///
  /// api: DELETE /api/v1/calendar/followed/{id}
  static Future<void> unfollow(int id) async {
    final response = await instance.authenticatedDelete(
      _apiUri('/calendar/followed/$id'),
    );
    if (response.statusCode != 204) {
      throw ApiException(response.statusCode, 'stop following a calendar');
    }
  }
}
