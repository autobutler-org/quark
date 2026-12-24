/// How an `OffsiteBackupCard` colors its status dot.
enum OffsiteBackupTone {
  /// Nothing to say yet: not set up, or waiting for the first copy.
  neutral,

  /// The copy is up to date.
  good,

  /// The copy is a little behind, paused, or trying again.
  attention,

  /// The copy has stopped and needs a person.
  problem,
}
