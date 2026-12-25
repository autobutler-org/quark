import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/phone_calendar.dart';
import 'package:quark/services/phone_calendar_stub.dart';
import 'package:quark/utils/phone_calendar_rrule.dart';

/// iOS and Android have a phone calendar; desktop has no channel and does
/// not.
PhoneCalendar phoneCalendarPlatform() =>
    defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android
    ? ChannelPhoneCalendar.instance
    : const UnsupportedPhoneCalendar();

/// The [PhoneCalendar] behind the app's own
/// `org.autobutler.quark/phone_calendar` channel (#4890):
/// `PhoneCalendarChannel.kt` on Android and `PhoneCalendarChannel.swift` on
/// iOS.
///
/// Times cross as milliseconds since the epoch. Android keeps a repeat rule
/// as text, so it sends and takes `rrule`, which [PhoneCalendarRrule] reads
/// and writes here; iOS sends and takes the rule's parts as `repeat`. A save
/// carries both and each phone reads its own.
class ChannelPhoneCalendar implements PhoneCalendar {
  ChannelPhoneCalendar._();

  /// The one instance: the channel has a single handler for what the phone
  /// sends back.
  static final ChannelPhoneCalendar instance = ChannelPhoneCalendar._();

  static const _channel = MethodChannel('org.autobutler.quark/phone_calendar');

  bool _handlerAttached = false;

  late final _changes = StreamController<void>.broadcast(
    onListen: _ensureHandler,
  );

  void _ensureHandler() {
    if (_handlerAttached || BindingBase.debugBindingType() == null) return;
    _handlerAttached = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _changes.add(null);
    });
  }

  @override
  bool get isSupported => true;

  @override
  Future<PhoneCalendarAccess> access() async =>
      _access(await _channel.invokeMethod<String>('access'));

  @override
  Future<PhoneCalendarAccess> requestAccess() async =>
      _access(await _channel.invokeMethod<String>('requestAccess'));

  @override
  Future<PhoneCalendarRef?> calendar(String id) async {
    final found = await _channel.invokeMapMethod<String, Object?>('calendar', {
      'id': id,
    });
    return found == null ? null : _ref(found);
  }

  @override
  Future<PhoneCalendarRef> createCalendar({
    required String title,
    bool allowCloud = false,
  }) async {
    try {
      final made = await _channel.invokeMapMethod<String, Object?>(
        'createCalendar',
        {'title': title, 'allowCloud': allowCloud},
      );
      return _ref(made!);
    } on PlatformException catch (e) {
      if (e.code == 'needs_cloud') throw const PhoneCalendarNeedsCloud();
      rethrow;
    }
  }

  @override
  Future<void> deleteCalendar(String id) =>
      _channel.invokeMethod<void>('deleteCalendar', {'id': id});

  @override
  Future<List<PhoneCalendarEvent>> events(
    String calendarId, {
    required DateTime from,
    required DateTime to,
  }) async {
    final rows = await _channel
        .invokeListMethod<Map<Object?, Object?>>('events', {
          'calendarId': calendarId,
          'from': from.millisecondsSinceEpoch,
          'to': to.millisecondsSinceEpoch,
        });
    return [for (final row in rows ?? const []) _event(row)];
  }

  @override
  Future<String> saveEvent(String calendarId, PhoneCalendarEvent event) async {
    final repeat = event.repeat;
    final id = await _channel.invokeMethod<String>('saveEvent', {
      'calendarId': calendarId,
      'id': event.id,
      'syncId': event.syncId,
      'title': event.title,
      'location': event.location,
      'notes': event.notes,
      'start': event.start.millisecondsSinceEpoch,
      'end': event.end.millisecondsSinceEpoch,
      'allDay': event.allDay,
      'timeZone': event.timeZone,
      'rrule': repeat == null ? null : PhoneCalendarRrule.encode(repeat),
      'repeat': repeat == null
          ? null
          : {
              'frequency': repeat.frequency.name,
              'interval': repeat.interval,
              'weekdays': repeat.weekdays,
              'weekOrdinal': repeat.weekOrdinal,
              'monthDays': repeat.monthDays,
              'months': repeat.months,
              'until': repeat.until?.millisecondsSinceEpoch,
            },
      'excludedStarts': [
        for (final start in event.excludedStarts) start.millisecondsSinceEpoch,
      ],
      'reminderMinutes': event.reminderMinutes,
      'originalId': event.originalId,
      'originalStart': event.originalStart?.millisecondsSinceEpoch,
    });
    return id!;
  }

  @override
  Future<void> deleteEvent(String calendarId, PhoneCalendarEvent event) =>
      _channel.invokeMethod<void>('deleteEvent', {
        'calendarId': calendarId,
        'id': event.id,
        'originalId': event.originalId,
        'originalStart': event.originalStart?.millisecondsSinceEpoch,
      });

  @override
  Future<void> acknowledge(String calendarId, List<String> ids) =>
      _channel.invokeMethod<void>('acknowledge', {
        'calendarId': calendarId,
        'ids': ids,
      });

  @override
  Stream<void> get changes => _changes.stream;

  // An answer this build does not know reads as no access, never as access.
  static PhoneCalendarAccess _access(String? name) =>
      PhoneCalendarAccess.values.firstWhere(
        (a) => a.name == name,
        orElse: () => PhoneCalendarAccess.denied,
      );

  // A store this build does not know is not trusted to stay on the phone.
  static PhoneCalendarRef _ref(Map<String, Object?> map) => PhoneCalendarRef(
    id: map['id']! as String,
    store: map['store'] == 'device'
        ? PhoneCalendarStore.device
        : PhoneCalendarStore.cloud,
  );

  static DateTime _time(Object? millis) =>
      DateTime.fromMillisecondsSinceEpoch(millis! as int, isUtc: true);

  static DateTime? _maybeTime(Object? millis) =>
      millis == null ? null : _time(millis);

  static List<DateTime> _times(Object? list) => [
    for (final millis in list as List<Object?>? ?? const []) _time(millis),
  ];

  static PhoneCalendarRepeat? _repeat(Map<Object?, Object?> row) {
    if (row['rrule'] case final String rule when rule.isNotEmpty) {
      return PhoneCalendarRrule.decode(rule);
    }
    final parts = row['repeat'] as Map<Object?, Object?>?;
    if (parts == null) return null;
    final frequency = PhoneCalendarFrequency.values
        .where((f) => f.name == parts['frequency'])
        .firstOrNull;
    return PhoneCalendarRepeat(
      frequency: frequency ?? PhoneCalendarFrequency.daily,
      interval: parts['interval'] as int? ?? 1,
      weekdays: (parts['weekdays'] as List<Object?>? ?? const []).cast<int>(),
      weekOrdinal: parts['weekOrdinal'] as int?,
      monthDays: (parts['monthDays'] as List<Object?>? ?? const []).cast<int>(),
      months: (parts['months'] as List<Object?>? ?? const []).cast<int>(),
      until: _maybeTime(parts['until']),
      supported: frequency != null && (parts['supported'] as bool? ?? true),
    );
  }

  static PhoneCalendarEvent _event(Map<Object?, Object?> row) =>
      PhoneCalendarEvent(
        id: row['id'] as String?,
        syncId: row['syncId'] as String?,
        title: row['title'] as String? ?? '',
        location: row['location'] as String? ?? '',
        notes: row['notes'] as String? ?? '',
        start: _time(row['start']),
        end: _time(row['end']),
        allDay: row['allDay'] as bool? ?? false,
        timeZone: row['timeZone'] as String? ?? '',
        repeat: _repeat(row),
        excludedStarts: _times(row['excludedStarts']),
        reminderMinutes: row['reminderMinutes'] as int?,
        originalId: row['originalId'] as String?,
        originalStart: _maybeTime(row['originalStart']),
        canceled: row['canceled'] as bool? ?? false,
        dirty: row['dirty'] as bool? ?? false,
        deleted: row['deleted'] as bool? ?? false,
        modified: _maybeTime(row['modified']),
        occurrenceStarts: row['occurrenceStarts'] == null
            ? null
            : _times(row['occurrenceStarts']),
      );
}
