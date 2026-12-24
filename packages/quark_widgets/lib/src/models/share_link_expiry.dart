/// Preset durations for an expiring public share link (#1338).
///
/// The default choice is [sevenDays]: long enough for a family member to open
/// the link comfortably without leaving a permanent link active by accident.
enum ShareLinkExpiry {
  /// Expires 24 hours from creation or extension.
  oneDay(seconds: 86400, label: '1 day'),

  /// Expires 7 days from creation or extension (the safe default).
  sevenDays(seconds: 604800, label: '7 days'),

  /// Expires 30 days from creation or extension.
  thirtyDays(seconds: 2592000, label: '30 days'),

  /// Does not expire until revoked.
  never(seconds: 0, label: 'Never');

  const ShareLinkExpiry({required this.seconds, required this.label});

  /// Duration sent to the Quark as `expiresInSeconds` (`0` means never).
  final int seconds;

  /// Plain-language label shown in chips and menus.
  final String label;
}
