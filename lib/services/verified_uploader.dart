import 'dart:async';
import 'dart:math' as math;

import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/connection_error.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/upload_config.dart';
import 'package:quark/utils/upload_session_record.dart';

/// Sends one file through an upload session with its SHA-256, so it lands
/// only if every byte arrived, and carries on with a session an earlier run
/// left open (#5574).
///
/// It sends and says how it went; what to send, when to stop and what to
/// record are the caller's. It holds one chunk in memory at a time.
class VerifiedUploader {
  /// Creates an uploader over [client] that keeps open sessions in
  /// [sessions].
  VerifiedUploader({
    required ResumableUploadClient client,
    required UploadSessionStore sessions,
    DateTime Function() now = DateTime.now,
    int chunkSizeBytes = UploadConfig.chunkSizeBytes,
    Duration chunkRetryBackoff = UploadConfig.chunkRetryBackoff,
  }) : _client = client,
       _sessions = sessions,
       _now = now,
       _chunkSizeBytes = chunkSizeBytes,
       _chunkRetryBackoff = chunkRetryBackoff;

  final ResumableUploadClient _client;
  final UploadSessionStore _sessions;
  final DateTime Function() _now;
  final int _chunkSizeBytes;
  final Duration _chunkRetryBackoff;

  /// How many times a file gets a new session after the Quark forgot the one
  /// it was using, which a restart does.
  static const int maxSessionAttempts = 3;

  /// Sends [source] to [fileName] in [rootDir] on the device [serial] and
  /// answers where it landed. A name already taken gets a numbered one, and a
  /// file that already holds these bytes under the name is the answer itself,
  /// with nothing sent.
  ///
  /// [baseSha256] is the SHA-256 of the copy at that place this upload
  /// replaces (#5576). The Quark keeps that copy as a version first. Where it
  /// can't, both stay and the answer is a numbered name. Throws an
  /// [UploadFailed] with [UploadFailure.baseChanged] when the Quark's copy is
  /// no longer that one or is gone, and [UploadFailure.notKept] when the old
  /// copy could not be kept, with the session left open for the next try.
  ///
  /// [shouldStop] is asked before every request. Throws an
  /// [UploadInterrupted] when it says so or the Quark cannot be reached, with
  /// the session kept for the next try, and an [UploadFailed] otherwise.
  Future<String> send({
    required UploadChunkSource source,
    required String rootDir,
    required String fileName,
    required String sha256,
    required bool Function() shouldStop,
    String? serial,
    String? baseSha256,
  }) async {
    final total = source.size;
    // The place is part of the key: a session opened for one folder must not
    // be finished for another, nor one that replaces a file for one that
    // does not.
    final key = [
      serial ?? '',
      rootDir,
      fileName,
      sha256,
      ?baseSha256,
    ].join('|');
    for (var attempt = 1; attempt <= maxSessionAttempts; attempt++) {
      _check(shouldStop);
      var record = await _guard(() => _resume(key, total));
      if (record == null) {
        final session = await _guard(
          () => _client.createSession(
            rootDir: rootDir,
            fileName: fileName,
            totalSize: total,
            serial: serial,
            conflict: baseSha256 == null
                ? UploadConflictChoice.keepBoth
                : UploadConflictChoice.replace,
            sha256: sha256,
            baseSha256: baseSha256,
          ),
        );
        if (session.existing) return session.path ?? '$rootDir/$fileName';
        record = UploadSessionRecord(
          fileKey: key,
          sessionId: session.sessionId,
          offset: session.offset,
          totalSize: total,
          fileName: fileName,
          createdAt: _now(),
        );
        _keep(record);
      }
      final landed = await _sendChunks(
        record,
        source,
        shouldStop,
        replaces: baseSha256 != null,
      );
      _sessions.remove(key);
      if (landed == null) continue;
      if (landed.sha256 != null && landed.sha256 != sha256) {
        throw const UploadFailed(UploadFailure.mismatch);
      }
      return landed.path ?? '$rootDir/$fileName';
    }
    throw const UploadFailed(UploadFailure.refused);
  }

  /// Keeps [record] for the next run. A file that goes in one chunk has
  /// nothing to carry on from, and most files are that small.
  void _keep(UploadSessionRecord record) {
    if (record.totalSize > _chunkSizeBytes) _sessions.write(record);
  }

  static void _check(bool Function() shouldStop) {
    if (shouldStop()) throw const UploadInterrupted('stopping', fatal: true);
  }

  /// The session kept for [key], at the offset the Quark says it has reached.
  Future<UploadSessionRecord?> _resume(String key, int total) async {
    final record = _sessions.read(key);
    if (record == null) return null;
    final status = await _client.getSession(record.sessionId);
    if (status != null && status.totalSize == total) {
      return record.copyWith(offset: status.offset);
    }
    _sessions.remove(key);
    if (status != null) unawaited(_client.deleteSession(record.sessionId));
    return null;
  }

  /// Sends [source] from [record]'s offset to the end. Null when the session
  /// is gone and another has to be opened.
  Future<ChunkAccepted?> _sendChunks(
    UploadSessionRecord record,
    UploadChunkSource source,
    bool Function() shouldStop, {
    required bool replaces,
  }) async {
    final total = record.totalSize;
    var offset = record.offset;
    var stalled = 0;
    while (true) {
      // Every byte is there but the file is not in place: the Quark tries
      // again when the last chunk is repeated.
      final start = offset < total
          ? offset
          : math.max(0, total - _chunkSizeBytes);
      final end = math.min(start + _chunkSizeBytes, total);
      final outcome = await _sendChunk(
        record.sessionId,
        source,
        start,
        end,
        shouldStop,
      );
      switch (outcome) {
        case ChunkAccepted(complete: true):
          return outcome;
        case ChunkAccepted(offset: final committed):
        case ChunkOffsetMismatch(offset: final committed):
          if (committed <= offset &&
              ++stalled > UploadConfig.maxChunkAttempts) {
            _sessions.remove(record.fileKey);
            throw const UploadFailed(UploadFailure.refused);
          }
          offset = committed;
          _keep(record.copyWith(offset: offset));
        case ChunkSessionGone():
          _sessions.remove(record.fileKey);
          // Canceled from the Jobs page: a new session would undo that.
          if (await _guard(() => _client.wasCanceled(record.sessionId))) {
            throw const UploadFailed(UploadFailure.canceled);
          }
          return null;
        case ChunkRejected(statusCode: 500) when replaces && end == total:
          // The old copy could not be kept, so it is still in place. The
          // session has every byte, and its last chunk can be sent again.
          _sessions.write(record.copyWith(offset: total));
          throw const UploadFailed(UploadFailure.notKept);
        case ChunkRejected(:final statusCode):
          _sessions.remove(record.fileKey);
          if (statusCode == 422) {
            throw const UploadFailed(UploadFailure.mismatch);
          }
          unawaited(_client.deleteSession(record.sessionId));
          throw _forStatus(statusCode);
      }
    }
  }

  /// Sends one chunk, again on a failed connection, up to
  /// [UploadConfig.maxChunkAttempts] times.
  Future<ChunkUploadOutcome> _sendChunk(
    String sessionId,
    UploadChunkSource source,
    int start,
    int end,
    bool Function() shouldStop,
  ) async {
    for (var attempt = 1; ; attempt++) {
      _check(shouldStop);
      try {
        return await _client.putChunk(
          sessionId: sessionId,
          source: source,
          start: start,
          end: end,
          totalSize: source.size,
        );
      } on UnauthorizedException {
        throw const UploadInterrupted('signed out', fatal: true);
      } catch (e) {
        // What is not the connection is the file itself, which another try
        // reads no better.
        if (!isQuarkUnreachableError(e)) {
          throw const UploadFailed(UploadFailure.unreadable);
        }
        if (attempt >= UploadConfig.maxChunkAttempts) {
          throw UploadInterrupted('chunk $start-$end: $e');
        }
        await Future<void>.delayed(_chunkRetryBackoff * attempt);
      }
    }
  }

  /// Sorts what [request] throws into "the Quark is not there" and "the
  /// Quark said no".
  static Future<T> _guard<T>(Future<T> Function() request) async {
    try {
      return await request();
    } on UnauthorizedException {
      throw const UploadInterrupted('signed out', fatal: true);
    } on ApiException catch (e) {
      throw _forStatus(e.statusCode);
    } catch (e) {
      throw UploadInterrupted('$e');
    }
  }

  /// A Quark that is busy or in trouble is tried again later; any other
  /// refusal is about this file.
  static Exception _forStatus(int status) => switch (status) {
    429 || >= 500 => UploadInterrupted('status $status'),
    412 => const UploadFailed(UploadFailure.baseChanged),
    _ => const UploadFailed(UploadFailure.refused),
  };
}

/// The Quark could not be reached or the caller is stopping, so the file is
/// left for the next run. [fatal] means the next file would fare no better.
class UploadInterrupted implements Exception {
  /// Creates the exception, with [reason] for the log.
  const UploadInterrupted(this.reason, {this.fatal = false});

  /// What happened, for the log.
  final String reason;

  /// Whether to stop sending altogether.
  final bool fatal;

  @override
  String toString() => reason;
}

/// Why one file did not land.
enum UploadFailure {
  /// The file could not be read.
  unreadable,

  /// What arrived is not what was hashed: usually the file changed since.
  mismatch,

  /// The Quark said no.
  refused,

  /// Someone canceled the upload from the Jobs page.
  canceled,

  /// The copy it was to replace is not the one named, or is gone.
  baseChanged,

  /// The copy it was to replace could not be kept as a version first.
  notKept,
}

/// One file did not land, and the next one may.
class UploadFailed implements Exception {
  /// Creates the exception.
  const UploadFailed(this.reason);

  /// Why.
  final UploadFailure reason;

  @override
  String toString() => 'upload failed: ${reason.name}';
}
