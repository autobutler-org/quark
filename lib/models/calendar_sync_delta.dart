import 'dart:convert';

import 'package:quark/models/calendar_event.dart';

/// Incremental or initial household calendar sync response from
/// `GET /api/v1/calendar/sync` (#4890, #5484).
class CalendarSyncDelta {
  /// Creates a sync delta response.
  const CalendarSyncDelta({
    required this.cursor,
    this.reset = false,
    this.events = const [],
    this.removedIds = const [],
  });

  /// Parses the wire JSON returned by `GET /api/v1/calendar/sync`.
  factory CalendarSyncDelta.fromJson(Map<String, dynamic> json) =>
      CalendarSyncDelta(
        cursor: json['cursor'] as String? ?? '',
        reset: json['reset'] as bool? ?? false,
        events: [
          for (final raw in json['events'] as List<dynamic>? ?? const [])
            CalendarEvent.fromJson(raw as Map<String, dynamic>),
        ],
        removedIds: [
          for (final raw in json['removedIds'] as List<dynamic>? ?? const [])
            (raw as num).toInt(),
        ],
      );

  /// Opaque sync token to pass back on the next sync pass.
  final String cursor;

  /// True when the supplied cursor was expired, changed scope, or could not be
  /// continued incrementally, meaning [events] holds the full current in-scope
  /// household set.
  final bool reset;

  /// Household events created or updated since the previous cursor (or the
  /// full in-scope set when [reset] is true or on initial sync).
  final List<CalendarEvent> events;

  /// Event IDs soft-deleted, purged, flipped to private by another owner, or
  /// moved out of scope since the previous cursor.
  final List<int> removedIds;
}

/// Thrown when a calendar write with `expectedSyncVersion` receives a
/// `409 Conflict` because the event moved ahead on the server (#4890, #5484).
class CalendarSyncConflictException implements Exception {
  /// Creates a sync conflict carrying [currentEvent] and [serverSyncVersion]
  /// when the server included them.
  const CalendarSyncConflictException({
    this.currentEvent,
    int? serverSyncVersion,
    this.message = 'event was changed since your last sync',
  }) : _serverSyncVersion = serverSyncVersion;

  /// Parses a `409 Conflict` JSON body (`{error, event}`). Safely handles an
  /// empty or non-JSON body when a proxy or older response omits details.
  factory CalendarSyncConflictException.fromResponseBody(String body) {
    if (body.trim().isNotEmpty) {
      try {
        final decoded = json.decode(body);
        if (decoded is Map<String, dynamic>) {
          final eventRaw = decoded['event'];
          final current = eventRaw is Map<String, dynamic>
              ? CalendarEvent.fromJson(eventRaw)
              : null;
          final rawVersion =
              (decoded['syncVersion'] as num?)?.toInt() ?? current?.syncVersion;
          final errorText = decoded['error'];
          return CalendarSyncConflictException(
            currentEvent: current,
            serverSyncVersion: rawVersion,
            message: errorText is String && errorText.trim().isNotEmpty
                ? errorText.trim()
                : 'event was changed since your last sync',
          );
        }
      } on FormatException {
        // Fall through to generic conflict exception.
      }
    }
    return const CalendarSyncConflictException();
  }

  /// The live event on the server at the moment of conflict, when returned.
  final CalendarEvent? currentEvent;

  final int? _serverSyncVersion;

  /// The live server `syncVersion`, when returned directly or on
  /// [currentEvent].
  int? get serverSyncVersion => _serverSyncVersion ?? currentEvent?.syncVersion;

  /// Diagnostic error text from the server.
  final String message;

  @override
  String toString() =>
      'CalendarSyncConflictException(version: $serverSyncVersion, '
      'eventId: ${currentEvent?.id})';
}
