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
  failed(Errors.documentNotSaved),

  /// The Quark has a newer copy. Nothing is saved until the user chooses.
  changed(Errors.documentChanged),

  /// The document was deleted or moved. Nothing is saved until the user
  /// chooses.
  missing(Errors.documentMissing);

  const DocumentSaveStatus(this.label);

  /// The words the user reads.
  final String label;

  /// Whether the last save did not land.
  bool get isProblem => switch (this) {
    waiting || failed || changed || missing => true,
    saved || saving || unsaved => false,
  };
}

/// Whether trying a failed save again can help.
enum DocumentSaveFailureKind {
  /// No answer, a busy Quark or a server error. Retried.
  transient,

  /// A refusal the same request would meet again: signed out, no permission,
  /// too large, or the folder or drive is gone. Not retried.
  refused,

  /// The document on the Quark is not the copy the edits started from (#5391).
  /// Not retried: the user chooses.
  changed,

  /// The document is no longer where it was. Not retried: the user chooses.
  missing,
}

/// Thrown when a save would have replaced a copy the edits did not start from,
/// or found the document [missing] (#5391).
class DocumentSaveConflict implements Exception {
  /// Creates a conflict with a newer copy, or with none at all when [missing].
  const DocumentSaveConflict({required this.missing});

  /// Whether the document was deleted or moved.
  final bool missing;
}

/// Why a save did not land.
class DocumentSaveFailure {
  /// Sorts [error], as thrown by the save, into a [kind].
  DocumentSaveFailure(this.error) : kind = _kindOf(error);

  /// What the save threw. Shown only through [Errors.message].
  final Object error;

  /// Whether the save is retried.
  final DocumentSaveFailureKind kind;

  /// Whether the user has to choose what happens to the edits.
  bool get isConflict => error is DocumentSaveConflict;

  /// Why, in words the user reads.
  String get message => switch (error) {
    DocumentSaveConflict(:final missing) => Errors.documentConflict(
      missing: missing,
    ),
    _ => Errors.message(error, 'save the document'),
  };

  static DocumentSaveFailureKind _kindOf(Object error) {
    if (error case DocumentSaveConflict(:final missing)) {
      return missing
          ? DocumentSaveFailureKind.missing
          : DocumentSaveFailureKind.changed;
    }
    final refused = switch (error) {
      _ when isQuarkUnreachableError(error) => false,
      DriveNotResponding() => true,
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
