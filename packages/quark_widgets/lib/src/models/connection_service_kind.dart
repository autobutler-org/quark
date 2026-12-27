/// Whose connection service a Quark uses for remote access, as
/// `ConnectionServicePanel` shows it.
enum ConnectionServiceKind {
  /// Autobutler's, the default.
  standard,

  /// One someone else runs, such as a relative or a community group.
  custom,

  /// A private network the household already has.
  ownNetwork,
}
