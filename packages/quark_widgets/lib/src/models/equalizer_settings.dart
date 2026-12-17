import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// A music equalizer's settings (#4766): ten bands an octave apart, from 31
/// Hz to 16 kHz, each turned up or down by up to [maxGainDb], and a
/// [preampDb] that turns everything up or down together.
///
/// Boosting a band can push the loudest moments past full scale, where they
/// distort. [appliedPreampDb] is the preamp a player should use: the one
/// chosen, lowered as far as the highest boost needs, so the equalizer
/// never adds gain overall.
///
/// [toJson] and [fromJson] keep it as a small map, for a settings store.
@immutable
class EqualizerSettings {
  /// Settings with [gainsDb] for each of the [bandHz], in order.
  EqualizerSettings({
    this.enabled = false,
    this.preampDb = 0,
    List<double>? gainsDb,
  }) : gainsDb = List.unmodifiable(
         (gainsDb ?? const <double>[]).length == bandHz.length
             ? gainsDb!.map(_clampGain)
             : List.filled(bandHz.length, 0.0),
       );

  /// Off, with every band and the preamp at zero.
  static final off = EqualizerSettings();

  /// The center frequency of each band, in Hz.
  static const bandHz = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

  /// How far a band or the preamp goes up or down, in dB.
  static const maxGainDb = 12.0;

  /// Whether the equalizer is in use. Off, music plays as it was made.
  final bool enabled;

  /// What the user set every band turned up or down by together, in dB.
  final double preampDb;

  /// Each band's gain in dB, one per [bandHz].
  final List<double> gainsDb;

  static double _clampGain(double db) =>
      db.isFinite ? db.clamp(-maxGainDb, maxGainDb).toDouble() : 0;

  /// Whether every band and the preamp are at zero, so it changes nothing.
  bool get isFlat => preampDb == 0 && gainsDb.every((g) => g == 0);

  /// Whether a player has anything to do: on and not flat.
  bool get isActive => enabled && !isFlat;

  /// The preamp a player should apply, in dB: [preampDb], lowered so that
  /// no band ends above 0 dB, and zero while it is off. It is never above
  /// zero, so the equalizer only ever makes room for a boost, never adds
  /// overall gain.
  double get appliedPreampDb {
    if (!enabled) return 0;
    final highest = gainsDb.fold<double>(0, (a, b) => math.max(a, b));
    return math.min(0, math.min(_clampGain(preampDb), -highest)).toDouble();
  }

  /// How much quieter than chosen [appliedPreampDb] plays, in dB: zero
  /// unless a boost needed the room.
  double get headroomDb =>
      enabled ? math.max(0, _clampGain(preampDb) - appliedPreampDb) : 0;

  /// These settings with the given fields replaced.
  EqualizerSettings copyWith({
    bool? enabled,
    double? preampDb,
    List<double>? gainsDb,
  }) => EqualizerSettings(
    enabled: enabled ?? this.enabled,
    preampDb: _clampGain(preampDb ?? this.preampDb),
    gainsDb: gainsDb ?? this.gainsDb,
  );

  /// These settings with band [index] at [db].
  EqualizerSettings withBand(int index, double db) =>
      copyWith(gainsDb: [...gainsDb]..[index] = _clampGain(db));

  /// The settings as a JSON-ready map.
  Map<String, Object> toJson() => {
    'enabled': enabled,
    'preampDb': preampDb,
    'gainsDb': gainsDb,
  };

  /// Settings read from [json], [off] for anything that is not a map
  /// [toJson] wrote. A missing or malformed field takes its default.
  static EqualizerSettings fromJson(Object? json) {
    if (json is! Map) return off;
    final enabled = json['enabled'];
    final preamp = json['preampDb'];
    final gains = json['gainsDb'];
    return EqualizerSettings(
      enabled: enabled is bool && enabled,
      preampDb: preamp is num ? _clampGain(preamp.toDouble()) : 0,
      gainsDb: gains is List && gains.every((g) => g is num)
          ? [for (final g in gains) (g as num).toDouble()]
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is EqualizerSettings &&
      other.enabled == enabled &&
      other.preampDb == preampDb &&
      listEquals(other.gainsDb, gainsDb);

  @override
  int get hashCode => Object.hash(enabled, preampDb, Object.hashAll(gainsDb));

  @override
  String toString() =>
      'EqualizerSettings(enabled: $enabled, preampDb: $preampDb, '
      'gainsDb: $gainsDb)';
}
