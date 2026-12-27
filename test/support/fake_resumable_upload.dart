import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:quark/models/upload_conflict.dart';
import 'package:quark/models/upload_session.dart';
import 'package:quark/services/resumable_upload_service.dart';
import 'package:quark/services/upload_chunk_source.dart';
import 'package:quark/utils/error_text.dart';

/// In-memory [UploadChunkSource] that records `putRange` calls and returns
/// [response] (or a 200 `{}` response when omitted).
class FakeUploadChunkSource implements UploadChunkSource {
  /// Creates a chunk source advertising [size] bytes.
  FakeUploadChunkSource(
    this.size, {
    this.lastModified,
    this.sha,
    http.Response? response,
  }) : _response = response;

  final http.Response? _response;

  @override
  final int size;

  @override
  final DateTime? lastModified;

  /// Optional stand-in content hash read by backup fakes.
  final String? sha;

  /// Whether [release] has been called.
  bool released = false;

  /// The URI passed to the most recent [putRange] call.
  late Uri uri;

  /// The headers passed to the most recent [putRange] call.
  Map<String, String>? headers;

  /// The start offset passed to the most recent [putRange] call.
  int? start;

  /// The exclusive end offset passed to the most recent [putRange] call.
  int? end;

  @override
  Future<http.Response> putRange({
    required Uri uri,
    required Map<String, String> headers,
    required int start,
    required int end,
  }) async {
    this.uri = uri;
    this.headers = headers;
    this.start = start;
    this.end = end;
    return _response ?? http.Response('{}', 200);
  }

  @override
  void release() => released = true;
}

/// An in-memory resumable upload session tracked by [FakeResumableUploadClient].
class FakeUploadSession {
  /// Creates a session record.
  FakeUploadSession({
    required this.rootDir,
    required this.fileName,
    required this.totalSize,
    this.serial,
    this.conflict,
    this.sha256,
    this.baseSha256,
    this.group,
    this.groupNames,
    this.offset = 0,
  });

  /// Destination directory on the Quark.
  final String rootDir;

  /// Target file name.
  final String fileName;

  /// Total byte length declared at session creation.
  final int totalSize;

  /// Target storage device serial, if any.
  final String? serial;

  /// Conflict resolution choice, if any.
  final UploadConflictChoice? conflict;

  /// Optional expected SHA-256 digest.
  final String? sha256;

  /// Optional expected SHA-256 digest of the copy being replaced (#5576).
  final String? baseSha256;

  /// Optional group identifier (e.g. Live Photo pair).
  final String? group;

  /// Optional group member names reserved together.
  final List<String>? groupNames;

  /// Committed byte offset so far.
  int offset;
}

/// In-memory [ResumableUploadClient] enforcing chunk offsets, idempotent
/// replays, missing sessions, and optional conflict/error/interception hooks.
class FakeResumableUploadClient implements ResumableUploadClient {
  /// Creates a fake resumable upload client.
  FakeResumableUploadClient({this.sessionIdPrefix = 'session'});

  /// Prefix used for generated session identifiers.
  final String sessionIdPrefix;

  /// Active sessions keyed by session id.
  final Map<String, FakeUploadSession> sessions = {};

  /// Session ids created via [createSession], in order.
  final List<String> created = [];

  /// Full session records created via [createSession], in order.
  final List<FakeUploadSession> createdSessions = [];

  /// Root directories passed to [createSession], in order.
  final List<String> createdRootDirs = [];

  /// File names passed to [createSession], in order.
  final List<String> createdFileNames = [];

  /// Conflict choices passed to [createSession], in order.
  final List<UploadConflictChoice?> createdConflicts = [];

  /// Session ids deleted via [deleteSession], in order.
  final List<String> deleted = [];

  /// Ranges sent to [putChunk] formatted as `start-end`, in order.
  final List<String> ranges = [];

  /// Ranges sent to [putChunk] as `(start, end)` tuples, in order.
  final List<(int start, int end)> chunks = [];

  /// Start offsets sent to [putChunk], in order.
  final List<int> chunkStarts = [];

  /// Sessions canceled from another client or the Jobs page.
  final Set<String> canceled = {};

  /// When true, [createSession] without a conflict choice throws 409.
  bool refuseUntilAnswered = false;

  /// When set, [getSession] throws this error instead of answering.
  Object? getSessionError;

  /// Called at the start of [putChunk], before recording or validating.
  Future<void> Function(int start)? onBeforeChunk;

  /// Steps in before the server handles a chunk; returning a non-null outcome
  /// forces that response, and throwing simulates a connection drop.
  Future<ChunkUploadOutcome?> Function(int attempt, int start, int end)?
  intercept;

  /// Total number of [putChunk] calls received.
  int puts = 0;
  int _counter = 0;

  /// Allocates the next generated session id.
  String nextSessionId() => '$sessionIdPrefix-${++_counter}';

  /// Seeds an already-open session as if created by an earlier page load.
  String seed({
    required String fileName,
    required int totalSize,
    String rootDir = '',
    int offset = 0,
  }) {
    final sessionId = 'seeded-${++_counter}';
    sessions[sessionId] = FakeUploadSession(
      rootDir: rootDir,
      fileName: fileName,
      totalSize: totalSize,
      offset: offset,
    );
    return sessionId;
  }

  @override
  Future<bool> wasCanceled(String sessionId) async =>
      canceled.contains(sessionId);

  @override
  Future<UploadSession> createSession({
    required String rootDir,
    required String fileName,
    required int totalSize,
    String? serial,
    UploadConflictChoice? conflict,
    String? sha256,
    String? baseSha256,
    String? group,
    List<String>? groupNames,
  }) async {
    createdConflicts.add(conflict);
    if (refuseUntilAnswered && conflict == null) {
      throw const ApiException(409, 'open an upload session');
    }
    final sessionId = nextSessionId();
    final session = FakeUploadSession(
      rootDir: rootDir,
      fileName: fileName,
      totalSize: totalSize,
      serial: serial,
      conflict: conflict,
      sha256: sha256,
      baseSha256: baseSha256,
      group: group,
      groupNames: groupNames,
    );
    sessions[sessionId] = session;
    created.add(sessionId);
    createdSessions.add(session);
    createdRootDirs.add(rootDir);
    createdFileNames.add(fileName);
    return UploadSession(sessionId: sessionId, offset: 0);
  }

  @override
  Future<ChunkUploadOutcome> putChunk({
    required String sessionId,
    required UploadChunkSource source,
    required int start,
    required int end,
    required int totalSize,
  }) async {
    puts++;
    if (onBeforeChunk case final hook?) {
      await hook(start);
    }
    ranges.add('$start-$end');
    chunks.add((start, end));
    chunkStarts.add(start);
    final forced = await intercept?.call(puts, start, end);
    if (forced != null) {
      return forced;
    }

    final session = sessions[sessionId];
    if (session == null) {
      return const ChunkSessionGone();
    }
    if (end <= session.offset && session.offset < session.totalSize) {
      // Idempotent replay after a response lost in flight.
      return ChunkAccepted(offset: session.offset, complete: false);
    }
    if (start != session.offset && end > session.offset) {
      return ChunkOffsetMismatch(offset: session.offset);
    }

    session.offset = math.max(session.offset, end);
    final complete = session.offset >= session.totalSize;
    if (complete) {
      sessions.remove(sessionId);
    }
    return ChunkAccepted(
      offset: session.offset,
      complete: complete,
      path: complete ? '${session.rootDir}/${session.fileName}' : null,
    );
  }

  @override
  Future<UploadSessionStatus?> getSession(String sessionId) async {
    final error = getSessionError;
    if (error != null) {
      throw error;
    }
    final session = sessions[sessionId];
    if (session == null) {
      return null;
    }
    return UploadSessionStatus(
      sessionId: sessionId,
      offset: session.offset,
      totalSize: session.totalSize,
      fileName: session.fileName,
      rootDir: session.rootDir,
    );
  }

  @override
  Future<void> deleteSession(String sessionId) async {
    deleted.add(sessionId);
    sessions.remove(sessionId);
  }
}
