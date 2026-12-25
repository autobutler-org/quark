import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';

/// The SHA-256 of a document's [bytes] in hex, as the Quark compares it when a
/// save says which copy it started from.
String documentSha256(List<int> bytes) => sha256.convert(bytes).toString();

/// Where a document's edits stand, as the editor's status shows it (#5389).
enum DocumentSaveStatus {
  /// The Quark has every edit.
  saved('Saved'),

  /// A save is on its way.
  saving('Saving'),

  /// There are edits no save has been sent for.
  unsaved('Unsaved'),

  /// A save failed and tries again by itself.
  waiting(Errors.documentWaitingForQuark),

  /// The Quark refused the save. Nothing happens until the user saves again.
  failed(Errors.documentNotSaved);

  const DocumentSaveStatus(this.label);

  /// The words the user reads.
  final String label;

  /// Whether the last save did not land.
  bool get isProblem => this == waiting || this == failed;
}

/// Whether trying a failed save again can help.
enum DocumentSaveFailureKind {
  /// No answer, a busy Quark or a server error. Retried.
  transient,

  /// A refusal the same request would meet again: signed out, no permission,
  /// too large, or the folder or drive is gone. Not retried.
  refused,
}

/// Why a save did not land.
class DocumentSaveFailure {
  /// Sorts [error], as thrown by the save, into a [kind].
  DocumentSaveFailure(this.error) : kind = _kindOf(error);

  /// What the save threw. Shown only through [Errors.message].
  final Object error;

  /// Whether the save is retried.
  final DocumentSaveFailureKind kind;

  static DocumentSaveFailureKind _kindOf(Object error) {
    final refused = switch (error) {
      _ when isQuarkUnreachableError(error) => false,
      ApiException(:final statusCode) => switch (statusCode) {
        408 || 425 || 429 => false,
        501 || 507 => true,
        _ => statusCode < 500,
      },
      UnauthorizedException() || MessageException() || Error() => true,
      _ => false,
    };
    return refused
        ? DocumentSaveFailureKind.refused
        : DocumentSaveFailureKind.transient;
  }
}

/// A document's encoded [bytes] as they stood at edit number [revision].
class DocumentSnapshot {
  /// Pairs [bytes] with the [revision] they were taken at.
  const DocumentSnapshot({required this.revision, required this.bytes});

  /// How many edits the document had taken.
  final int revision;

  /// The file's content.
  final Uint8List bytes;
}
