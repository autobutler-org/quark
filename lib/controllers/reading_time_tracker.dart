import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:quark/models/reading_stats.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/services/settings_service.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/reading_duration.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Sends active reading seconds for a book on a local `YYYY-MM-DD` day;
/// [ReadingStateService.recordTime] by default.
typedef RecordReadingTimeFn =
    Future<RecordedReadingTime> Function(
      String relPath, {
      String? serial,
      required String day,
      required int seconds,
      String title,
    });

/// Reads whether the signed-in reader keeps reading history;
/// [SettingsService.getMyReadingHistoryEnabled] by default.
typedef LoadReadingHistoryEnabledFn = Future<bool> Function();

/// Clock source for active reading time accounting; [DateTime.now] by default.
typedef ReadingClockFn = DateTime Function();

/// One unsent batch of reading time kept locally until the Quark accepts it
/// (#4918).
@immutable
class PendingReadingBatch {
  /// Creates a pending batch for a book on one local calendar day.
  const PendingReadingBatch({
    required this.relPath,
    required this.day,
    required this.seconds,
    this.serial = '',
    this.title = '',
  });

  /// Decodes a persisted batch from JSON.
  factory PendingReadingBatch.fromJson(Map<String, dynamic> json) =>
      PendingReadingBatch(
        relPath: json['relPath']?.toString() ?? '',
        serial: json['serial']?.toString() ?? '',
        day: json['day']?.toString() ?? '',
        seconds: (json['seconds'] as num?)?.toInt() ?? 0,
        title: json['title']?.toString() ?? '',
      );

  /// The book's files-relative path.
  final String relPath;

  /// The drive the book is on; empty for the internal drive.
  final String serial;

  /// The reader's local calendar day, `YYYY-MM-DD`.
  final String day;

  /// Unsent active reading seconds.
  final int seconds;

  /// The book's title at the time it was read.
  final String title;

  /// Stable map key combining drive, book path, and day.
  String get key => '$serial\u0000$relPath\u0000$day';

  /// Returns a copy with updated [seconds] and optional [title].
  PendingReadingBatch copyWith({int? seconds, String? title}) =>
      PendingReadingBatch(
        relPath: relPath,
        serial: serial,
        day: day,
        seconds: seconds ?? this.seconds,
        title: title ?? this.title,
      );

  /// Serializes this batch for local retry storage.
  Map<String, dynamic> toJson() => {
    'relPath': relPath,
    'serial': serial,
    'day': day,
    'seconds': seconds,
    'title': title,
  };
}

/// Counts active reading time while a book is open and sends it in small
/// batches to `POST /api/v1/reading/time` (#4918).
///
/// Time counts only while the app is in the foreground ([AppLifecycleState.resumed])
/// AND the reader turned a page or scrolled within [idleCutoff] (2 minutes by
/// default). Accumulated time is flushed every [batchInterval], when the app
/// leaves the foreground, and when [dispose] runs.
///
/// Any batch whose send fails stays queued locally (and is persisted in
/// `SharedPreferences` when [persistPending] is true) so a later flush retries
/// it. When `"Keep my reading history"` is off, nothing is accumulated or sent.
class ReadingTimeTracker {
  /// Creates a tracker for the book at [relPath] on [serial].
  ReadingTimeTracker({
    required this.relPath,
    this.serial,
    required this.title,
    this.recordTime = ReadingStateService.recordTime,
    this.loadHistoryEnabled = SettingsService.getMyReadingHistoryEnabled,
    this.now = DateTime.now,
    this.idleCutoff = BookReaderConfig.readingIdleCutoff,
    this.batchInterval = BookReaderConfig.readingTimeBatchInterval,
    this.maxBatchSeconds = BookReaderConfig.readingTimeMaxBatchSeconds,
    this.persistPending = true,
  });

  /// `SharedPreferences` key holding unsent reading time batches for retry.
  static const pendingBatchesPrefKey = 'reading_time_pending_batches';

  /// The book's files-relative path.
  final String relPath;

  /// The drive the book is on; null or empty for the internal drive.
  final String? serial;

  /// Supplies the book's current display title (resolved once the manifest
  /// loads).
  final String Function() title;

  /// Sends one reading time batch to the Quark.
  final RecordReadingTimeFn recordTime;

  /// Checks whether the reader has `"Keep my reading history"` enabled.
  final LoadReadingHistoryEnabledFn loadHistoryEnabled;

  /// Current time provider; inject in tests for deterministic timing.
  final ReadingClockFn now;

  /// Idle timeout after the last scroll or page turn before counting stops.
  final Duration idleCutoff;

  /// Interval between periodic background flushes while reading.
  final Duration batchInterval;

  /// Maximum seconds sent per API request.
  final int maxBatchSeconds;

  /// Whether failed batches are persisted across reader sessions in
  /// `SharedPreferences`.
  final bool persistPending;

  bool _started = false;
  bool _disposed = false;
  bool _inForeground = true;
  bool? _historyEnabled;
  DateTime? _lastActivityAt;
  DateTime? _lastAccountedAt;
  int _remainderMs = 0;
  final Map<String, PendingReadingBatch> _pending = {};
  Timer? _timer;
  bool _flushing = false;
  bool _flushAgain = false;

  /// Total unsent seconds currently buffered locally (for diagnostics/tests).
  int get pendingSeconds =>
      _pending.values.fold<int>(0, (sum, batch) => sum + batch.seconds);

  /// Whether reading history recording is known to be enabled, disabled, or
  /// not yet checked (`null`).
  bool? get historyEnabled => _historyEnabled;

  /// Begins tracking once the book is open and readable.
  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    final current = now();
    _lastActivityAt = current;
    _lastAccountedAt = current;

    if (persistPending) {
      await _loadPersistedPending();
    }
    if (_disposed) return;

    try {
      final enabled = await loadHistoryEnabled();
      if (_disposed) return;
      _historyEnabled = enabled;
      if (!enabled) {
        await _clearPending();
        return;
      }
    } catch (_) {
      // Offline or transient error: keep _historyEnabled null so flush retries
      // checking the setting before sending anything.
    }

    _startTimerIfNeeded();
    if (_historyEnabled == true && _pending.isNotEmpty) {
      unawaited(flush());
    }
  }

  /// Notes a page turn or scroll, keeping active reading time counting for
  /// another [idleCutoff].
  void recordActivity() {
    if (!_started || _disposed) return;
    final current = now();
    _accountUpTo(current);
    if (_inForeground) {
      _lastActivityAt = current;
    }
  }

  /// Updates whether the app is in the foreground. Moving to the background
  /// stops counting immediately and flushes any accumulated reading time.
  void setLifecycleState(AppLifecycleState state) {
    if (!_started || _disposed) return;
    final foreground = state == AppLifecycleState.resumed;
    if (foreground == _inForeground) return;
    final current = now();
    _accountUpTo(current);
    _inForeground = foreground;
    if (!foreground) {
      _timer?.cancel();
      _timer = null;
      unawaited(flush());
    } else {
      _lastActivityAt = current;
      _lastAccountedAt = current;
      _startTimerIfNeeded();
    }
  }

  /// Accounts active reading time up to [now] and sends any queued batches.
  ///
  /// Failed sends stay in the local queue for the next flush. Sends nothing at
  /// all when `"Keep my reading history"` is off.
  Future<void> flush() async {
    if (!_started) return;
    _accountUpTo(now());
    if (_flushing) {
      _flushAgain = true;
      return;
    }
    _flushing = true;
    try {
      do {
        _flushAgain = false;
        _accountUpTo(now());
        if (_historyEnabled == false) {
          await _clearPending();
          break;
        }
        if (_pending.isEmpty) break;

        if (_historyEnabled == null) {
          try {
            final enabled = await loadHistoryEnabled();
            _historyEnabled = enabled;
            if (!enabled) {
              await _clearPending();
              break;
            }
          } catch (_) {
            await _savePersistedPending();
            break;
          }
        }

        final sentAll = await _drainPending();
        if (!sentAll) break;
      } while (_flushAgain);
    } finally {
      _flushing = false;
    }
  }

  /// Stops the periodic timer and flushes any remaining active reading time.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    if (_started) {
      await flush();
    }
  }

  void _startTimerIfNeeded() {
    if (_disposed || !_inForeground || _historyEnabled == false) return;
    if (_timer != null) return;
    if (batchInterval <= Duration.zero) return;
    _timer = Timer.periodic(batchInterval, (_) => unawaited(flush()));
  }

  void _accountUpTo(DateTime current) {
    if (!_started || _historyEnabled == false) {
      _lastAccountedAt = current;
      return;
    }
    final previous = _lastAccountedAt;
    if (previous == null || !current.isAfter(previous)) {
      _lastAccountedAt = current;
      return;
    }
    if (!_inForeground) {
      _lastAccountedAt = current;
      return;
    }
    final lastActivity = _lastActivityAt;
    if (lastActivity == null) {
      _lastAccountedAt = current;
      return;
    }
    final activeEnd = lastActivity.add(idleCutoff);
    if (!previous.isBefore(activeEnd)) {
      _lastAccountedAt = current;
      return;
    }
    final effectiveEnd = current.isBefore(activeEnd) ? current : activeEnd;
    _creditRange(previous, effectiveEnd);
    _lastAccountedAt = current;
  }

  void _creditRange(DateTime start, DateTime end) {
    var cursor = start;
    while (cursor.isBefore(end)) {
      final nextMidnight = DateTime(cursor.year, cursor.month, cursor.day + 1);
      final segmentEnd = end.isBefore(nextMidnight) ? end : nextMidnight;
      final elapsedMs = segmentEnd.difference(cursor).inMilliseconds;
      final totalMs = _remainderMs + elapsedMs;
      final wholeSeconds = totalMs ~/ 1000;
      _remainderMs = totalMs % 1000;
      if (wholeSeconds > 0) {
        _addPending(formatReadingDay(cursor), wholeSeconds);
      }
      cursor = segmentEnd;
    }
  }

  void _addPending(String day, int seconds) {
    final batch = PendingReadingBatch(
      relPath: relPath,
      serial: serial ?? '',
      day: day,
      seconds: seconds,
      title: title(),
    );
    final existing = _pending[batch.key];
    _pending[batch.key] = existing == null
        ? batch
        : existing.copyWith(
            seconds: existing.seconds + seconds,
            title: batch.title.isNotEmpty ? batch.title : existing.title,
          );
  }

  Future<bool> _drainPending() async {
    final keys = _pending.keys.toList();
    for (final key in keys) {
      while (true) {
        final current = _pending[key];
        if (current == null || current.seconds <= 0) {
          _pending.remove(key);
          break;
        }
        final chunk = math.min(current.seconds, maxBatchSeconds);
        try {
          final result = await recordTime(
            current.relPath,
            serial: current.serial.isEmpty ? null : current.serial,
            day: current.day,
            seconds: chunk,
            title: current.title,
          );
          if (!result.recorded) {
            _historyEnabled = false;
            await _clearPending();
            return true;
          }
          final latest = _pending[key];
          if (latest != null) {
            final remaining = latest.seconds - chunk;
            if (remaining <= 0) {
              _pending.remove(key);
            } else {
              _pending[key] = latest.copyWith(seconds: remaining);
            }
          }
          await _savePersistedPending();
        } catch (e) {
          debugPrint('Recording reading time failed: $e');
          await _savePersistedPending();
          return false;
        }
      }
    }
    return true;
  }

  Future<void> _clearPending() async {
    _pending.clear();
    _remainderMs = 0;
    await _savePersistedPending();
  }

  Future<void> _loadPersistedPending() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(pendingBatchesPrefKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final entry in decoded.whereType<Map<String, dynamic>>()) {
        final batch = PendingReadingBatch.fromJson(entry);
        if (batch.relPath.isEmpty || batch.day.isEmpty || batch.seconds <= 0) {
          continue;
        }
        final existing = _pending[batch.key];
        _pending[batch.key] = existing == null
            ? batch
            : existing.copyWith(seconds: existing.seconds + batch.seconds);
      }
    } catch (_) {
      // Unreadable preferences never block opening a book.
    }
  }

  Future<void> _savePersistedPending() async {
    if (!persistPending) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_pending.isEmpty) {
        await prefs.remove(pendingBatchesPrefKey);
      } else {
        await prefs.setString(
          pendingBatchesPrefKey,
          jsonEncode([for (final b in _pending.values) b.toJson()]),
        );
      }
    } catch (_) {
      // Persisting retries is best-effort; in-memory queue stays intact.
    }
  }
}
