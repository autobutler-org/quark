/// Whether a calendar reminder alerts the device the form is open on (#4845),
/// and the line the event form shows under its reminder choices for each
/// case.
///
/// The caller works out which applies; the package only words it.
enum CalendarPhoneAlerts {
  /// A device that cannot alert, such as a browser or a computer: the
  /// reminder shows in the app, and phones with the app alert.
  elsewhere(
    'Shows in Upcoming, and as an alert on phones and Macs with the Quark app.',
  ),

  /// This phone alerts when the reminder is due.
  on("You'll get an alert on this device."),

  /// Calendar alerts are turned off for this phone in Settings.
  switchedOff(
    'Alerts are off for this device. To get them, turn on Calendar alerts '
    'in Settings.',
  ),

  /// The phone does not let the app show notifications.
  blocked(
    "Alerts are off for this device. To get them, allow notifications for "
    "Quark in your device's settings.",
  );

  const CalendarPhoneAlerts(this.note);

  /// The line under the reminder choices.
  final String note;
}
