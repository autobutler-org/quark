import 'package:flutter/foundation.dart';
import 'package:quark/models/reading_state.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookLocator;

/// A reader's last place in one book cached on this device (#4849).
///
/// Kept beside the Quark's state so a dropped connection never loses where
/// the reader stopped, offline edits carry [pendingSync] until pushed to the
/// Quark, and reopening compares [updatedAt] against the Quark's timestamp.
@immutable
class LocalReadingPlace {
  /// Creates a cached reading place.
  const LocalReadingPlace({
    required this.locator,
    required this.progress,
    required this.updatedAt,
    this.deviceId = '',
    this.deviceName = '',
    this.pendingSync = false,
  });

  /// The reader's opaque locator string, as `ReadingState.encodeBookLocator`
  /// produces it.
  final String locator;

  /// How far through the book the place is, 0 to 1.
  final double progress;

  /// When this place was recorded, in UTC.
  final DateTime updatedAt;

  /// Stable identifier for the device install that wrote this place, empty
  /// when the place was adopted from another device.
  final String deviceId;

  /// Human-readable name of the device that wrote this place.
  final String deviceName;

  /// Whether this place still needs to be pushed to the Quark.
  final bool pendingSync;

  /// The EPUB locator in [locator], or null when empty or unreadable.
  BookLocator? get bookLocator => ReadingState(locator: locator).bookLocator;

  /// Returns a copy with the given fields replaced.
  LocalReadingPlace copyWith({
    String? locator,
    double? progress,
    DateTime? updatedAt,
    String? deviceId,
    String? deviceName,
    bool? pendingSync,
  }) => LocalReadingPlace(
    locator: locator ?? this.locator,
    progress: progress ?? this.progress,
    updatedAt: updatedAt ?? this.updatedAt,
    deviceId: deviceId ?? this.deviceId,
    deviceName: deviceName ?? this.deviceName,
    pendingSync: pendingSync ?? this.pendingSync,
  );

  /// Encodes this place for local JSON persistence.
  Map<String, Object?> toJson() => {
    'locator': locator,
    'progress': progress,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'deviceId': deviceId,
    'deviceName': deviceName,
    'pendingSync': pendingSync,
  };

  /// Decodes a stored entry, or returns null when required fields are missing
  /// or malformed.
  static LocalReadingPlace? fromJson(Map<String, dynamic> json) {
    final locator = json['locator'] as String? ?? '';
    final updatedAt = DateTime.tryParse(json['updatedAt'] as String? ?? '');
    if (locator.isEmpty || updatedAt == null) return null;
    return LocalReadingPlace(
      locator: locator,
      progress: ((json['progress'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
      updatedAt: updatedAt.toUtc(),
      deviceId: json['deviceId'] as String? ?? '',
      deviceName: json['deviceName'] as String? ?? '',
      pendingSync: json['pendingSync'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalReadingPlace &&
          locator == other.locator &&
          progress == other.progress &&
          updatedAt.toUtc() == other.updatedAt.toUtc() &&
          deviceId == other.deviceId &&
          deviceName == other.deviceName &&
          pendingSync == other.pendingSync;

  @override
  int get hashCode => Object.hash(
    locator,
    progress,
    updatedAt.toUtc(),
    deviceId,
    deviceName,
    pendingSync,
  );
}
