import 'package:quark/controllers/followed_calendars_controller.dart';

/// A [FollowedCalendarsController] for a household that follows no
/// calendars, so a calendar test never reaches for a Quark (#4885).
FollowedCalendarsController noFollowedCalendars() =>
    FollowedCalendarsController(
      listFollowed: () async => const [],
      loadMySettings: () async => const {},
    );
