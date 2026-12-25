import 'package:quark/services/phone_calendar.dart';

/// Web: a browser has no phone calendar.
PhoneCalendar phoneCalendarPlatform() => const UnsupportedPhoneCalendar();

/// The [PhoneCalendar] of a platform without one, web and desktop: it is not
/// supported, access is denied, and everything else throws.
class UnsupportedPhoneCalendar implements PhoneCalendar {
  /// Creates it.
  const UnsupportedPhoneCalendar();

  static Never _unsupported() =>
      throw UnsupportedError('This platform has no phone calendar.');

  @override
  bool get isSupported => false;

  @override
  Future<PhoneCalendarAccess> access() async => PhoneCalendarAccess.denied;

  @override
  Future<PhoneCalendarAccess> requestAccess() async =>
      PhoneCalendarAccess.denied;

  @override
  Future<PhoneCalendarRef?> calendar(String id) async => _unsupported();

  @override
  Future<PhoneCalendarRef> createCalendar({
    required String title,
    bool allowCloud = false,
  }) async => _unsupported();

  @override
  Future<void> deleteCalendar(String id) async => _unsupported();

  @override
  Future<List<PhoneCalendarEvent>> events(
    String calendarId, {
    required DateTime from,
    required DateTime to,
  }) async => _unsupported();

  @override
  Future<String> saveEvent(String calendarId, PhoneCalendarEvent event) async =>
      _unsupported();

  @override
  Future<void> deleteEvent(String calendarId, PhoneCalendarEvent event) async =>
      _unsupported();

  @override
  Future<void> acknowledge(String calendarId, List<String> ids) async =>
      _unsupported();

  @override
  Stream<void> get changes => const Stream.empty();
}
