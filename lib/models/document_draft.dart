import 'dart:typed_data';

/// Unsaved edits to one document, kept on this device until its save lands
/// (#5390).
class DocumentDraft {
  /// Creates a draft of the document at [path].
  const DocumentDraft({
    required this.path,
    required this.bytes,
    required this.writtenAt,
    this.serial,
    this.baseSha256,
  });

  /// The document's path on its device.
  final String path;

  /// The serial of the drive the document is on, or null for the internal one.
  final String? serial;

  /// The document as it would have been saved, edits included.
  final Uint8List bytes;

  /// The SHA-256 of the copy on the Quark the edits started from, or null when
  /// it isn't known.
  final String? baseSha256;

  /// When the draft was written, on this device's clock.
  final DateTime writtenAt;
}
