/// How a [RemoteAccessDiagnostic] reads at a glance.
enum RemoteAccessDiagnosticTone {
  /// Working as it should.
  good,

  /// Not working yet, or worth a look.
  warning,

  /// Broken.
  problem,

  /// A fact with no judgment, such as a time.
  neutral,
}

/// One line of a remote access diagnostics view (#3613): what is being
/// described and how it stands, already in plain words.
class RemoteAccessDiagnostic {
  /// Creates a line named [label] showing [value].
  const RemoteAccessDiagnostic({
    required this.id,
    required this.label,
    required this.value,
    this.tone = RemoteAccessDiagnosticTone.neutral,
  });

  /// A stable name for the line, used in its key.
  final String id;

  /// What the line describes, such as "Turned on".
  final String label;

  /// How it stands, such as "Yes, by an admin".
  final String value;

  /// How [value] reads at a glance.
  final RemoteAccessDiagnosticTone tone;
}
