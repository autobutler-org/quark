/// A file the Quark already holds, found by its content hash (#5577).
class KnownFile {
  /// Creates the location of the file whose SHA-256 is [hash].
  const KnownFile({
    required this.hash,
    required this.serial,
    required this.path,
    required this.inHome,
  });

  /// The SHA-256 asked about, in lowercase hex.
  final String hash;

  /// The device the file is on, empty for built-in storage.
  final String serial;

  /// Where the file is on that device.
  final String path;

  /// Whether the file is in the signed-in account's own home. Anywhere else,
  /// someone other than the account could delete it.
  final bool inHome;

  /// Reads one entry of the Quark's answer, or null when it is not one.
  static KnownFile? tryParse(Object? json) => switch (json) {
    {'hash': final String hash, 'path': final String path} => KnownFile(
      hash: hash,
      serial: json['serial'] as String? ?? '',
      path: path,
      inHome: json['inHome'] == true,
    ),
    _ => null,
  };
}
