/// Pure-Dart frame-timing percentile calculator and budget evaluator for the
/// Photos scale-scroll integration tests (#4670).
///
/// Kept free of `dart:io` and `dart:ui` so it compiles identically on the Dart
/// VM (unit tests), Chrome web, and iOS.
library;

/// One frame's build and raster durations, as reported by Flutter's
/// `FrameTiming` callback.
class FrameTimingSample {
  /// Creates a sample with [build] and [raster] durations.
  const FrameTimingSample({required this.build, required this.raster});

  /// Time spent on the UI thread building and laying out the frame.
  final Duration build;

  /// Time spent on the raster thread compositing and uploading textures.
  final Duration raster;

  /// Combined build + raster work for the frame.
  Duration get total => build + raster;
}

/// Summary statistics (in milliseconds) for a series of frame durations.
class FrameTimingPercentiles {
  /// Creates a percentile summary.
  const FrameTimingPercentiles({
    required this.p50Ms,
    required this.p95Ms,
    required this.p99Ms,
    required this.maxMs,
    required this.meanMs,
  });

  /// Computes p50, p95, p99, max, and mean in milliseconds from [durations]
  /// using the nearest-rank percentile method. Returns all zeros when empty.
  factory FrameTimingPercentiles.compute(Iterable<Duration> durations) {
    final sortedUs = [for (final d in durations) d.inMicroseconds]..sort();
    if (sortedUs.isEmpty) {
      return const FrameTimingPercentiles(
        p50Ms: 0,
        p95Ms: 0,
        p99Ms: 0,
        maxMs: 0,
        meanMs: 0,
      );
    }
    double percentile(double p) {
      final rank = ((p / 100.0) * sortedUs.length).ceil().clamp(
        1,
        sortedUs.length,
      );
      return sortedUs[rank - 1] / 1000.0;
    }

    final sumUs = sortedUs.fold<int>(0, (sum, value) => sum + value);
    return FrameTimingPercentiles(
      p50Ms: percentile(50),
      p95Ms: percentile(95),
      p99Ms: percentile(99),
      maxMs: sortedUs.last / 1000.0,
      meanMs: (sumUs / sortedUs.length) / 1000.0,
    );
  }

  /// Median duration in milliseconds.
  final double p50Ms;

  /// 95th-percentile duration in milliseconds.
  final double p95Ms;

  /// 99th-percentile duration in milliseconds.
  final double p99Ms;

  /// Worst (maximum) duration in milliseconds.
  final double maxMs;

  /// Arithmetic mean duration in milliseconds.
  final double meanMs;

  /// Serializes the percentiles for JSON reporting.
  Map<String, dynamic> toJson() => {
    'p50Ms': p50Ms,
    'p95Ms': p95Ms,
    'p99Ms': p99Ms,
    'maxMs': maxMs,
    'meanMs': meanMs,
  };
}

/// Aggregated build, raster, and combined frame-timing percentiles.
class FrameTimingSummary {
  /// Creates a summary from precomputed [build], [raster], and [total]
  /// percentiles over [frameCount] frames.
  const FrameTimingSummary({
    required this.frameCount,
    required this.build,
    required this.raster,
    required this.total,
  });

  /// Aggregates [samples] into build, raster, and combined percentiles.
  factory FrameTimingSummary.fromSamples(Iterable<FrameTimingSample> samples) {
    final list = samples.toList(growable: false);
    return FrameTimingSummary(
      frameCount: list.length,
      build: FrameTimingPercentiles.compute(list.map((s) => s.build)),
      raster: FrameTimingPercentiles.compute(list.map((s) => s.raster)),
      total: FrameTimingPercentiles.compute(list.map((s) => s.total)),
    );
  }

  /// Number of recorded frames.
  final int frameCount;

  /// UI-thread build duration percentiles.
  final FrameTimingPercentiles build;

  /// Raster-thread duration percentiles.
  final FrameTimingPercentiles raster;

  /// Combined (`build + raster`) frame-work percentiles.
  final FrameTimingPercentiles total;

  /// Serializes the summary for JSON reporting.
  Map<String, dynamic> toJson() => {
    'frameCount': frameCount,
    'build': build.toJson(),
    'raster': raster.toJson(),
    'total': total.toJson(),
  };
}

/// Configurable p95 frame-timing budgets.
class FrameTimingBudget {
  /// Creates a budget requiring at least [minFrameCount] frames with build p95
  /// at or below [maxBuildP95Ms], raster p95 at or below [maxRasterP95Ms], and
  /// optionally combined (`build + raster`) p95 at or below [maxTotalP95Ms].
  const FrameTimingBudget({
    required this.maxBuildP95Ms,
    required this.maxRasterP95Ms,
    this.maxTotalP95Ms,
    this.minFrameCount = 1,
  });

  /// Target budget for 60 fps hardware-accelerated devices (~16.67 ms per
  /// thread).
  static const device = FrameTimingBudget(
    maxBuildP95Ms: 16.0,
    maxRasterP95Ms: 16.0,
    maxTotalP95Ms: 32.0,
  );

  /// Default budget for a profile build in software-rendered headless Chrome
  /// on a CI runner. Loose enough to absorb shared-runner jitter while still
  /// catching severe layout or texture-upload stalls.
  static const headlessCi = FrameTimingBudget(
    maxBuildP95Ms: 50.0,
    maxRasterP95Ms: 50.0,
    maxTotalP95Ms: 90.0,
  );

  /// Default budget for the iOS Simulator on a CI runner, which only runs debug
  /// builds: unoptimized code with every assert on. The first complete 10,000
  /// photo run measured a build p95 of 128 ms (#5211), where Chrome's profile
  /// build took 34 ms over the same scroll, so this only catches a build that
  /// gets about twice as slow. It says nothing about frame rates on a device.
  static const debugSimulator = FrameTimingBudget(
    maxBuildP95Ms: 250.0,
    maxRasterP95Ms: 50.0,
    maxTotalP95Ms: 260.0,
  );

  /// Maximum allowed p95 UI-thread build duration in milliseconds.
  final double maxBuildP95Ms;

  /// Maximum allowed p95 raster-thread duration in milliseconds.
  final double maxRasterP95Ms;

  /// Optional maximum allowed p95 combined (`build + raster`) duration in
  /// milliseconds.
  final double? maxTotalP95Ms;

  /// Minimum number of frames required for a valid measurement.
  final int minFrameCount;

  /// Evaluates [summary] against this budget.
  FrameTimingEvaluation evaluate(FrameTimingSummary summary) {
    final violations = <String>[];
    if (summary.frameCount < minFrameCount) {
      violations.add(
        'recorded ${summary.frameCount} frames, expected at least '
        '$minFrameCount',
      );
    } else {
      if (summary.build.p95Ms > maxBuildP95Ms) {
        violations.add(
          'build p95 ${summary.build.p95Ms.toStringAsFixed(2)} ms exceeded '
          'budget ${maxBuildP95Ms.toStringAsFixed(2)} ms',
        );
      }
      if (summary.raster.p95Ms > maxRasterP95Ms) {
        violations.add(
          'raster p95 ${summary.raster.p95Ms.toStringAsFixed(2)} ms exceeded '
          'budget ${maxRasterP95Ms.toStringAsFixed(2)} ms',
        );
      }
      final totalLimit = maxTotalP95Ms;
      if (totalLimit != null && summary.total.p95Ms > totalLimit) {
        violations.add(
          'total p95 ${summary.total.p95Ms.toStringAsFixed(2)} ms exceeded '
          'budget ${totalLimit.toStringAsFixed(2)} ms',
        );
      }
    }
    return FrameTimingEvaluation(
      summary: summary,
      budget: this,
      violations: List.unmodifiable(violations),
    );
  }

  /// Serializes the budget thresholds for JSON reporting.
  Map<String, dynamic> toJson() => {
    'maxBuildP95Ms': maxBuildP95Ms,
    'maxRasterP95Ms': maxRasterP95Ms,
    if (maxTotalP95Ms != null) 'maxTotalP95Ms': maxTotalP95Ms,
    'minFrameCount': minFrameCount,
  };
}

/// Outcome of evaluating a [FrameTimingSummary] against a [FrameTimingBudget].
class FrameTimingEvaluation {
  /// Creates an evaluation outcome.
  const FrameTimingEvaluation({
    required this.summary,
    required this.budget,
    required this.violations,
  });

  /// Measured frame-timing summary.
  final FrameTimingSummary summary;

  /// Budget evaluated against.
  final FrameTimingBudget budget;

  /// Human-readable budget violations; empty when [passed] is true.
  final List<String> violations;

  /// Whether every budget threshold was satisfied.
  bool get passed => violations.isEmpty;

  /// Concise one-line summary for test logs and failure messages.
  String formatSummary() {
    final status = passed ? 'PASS' : 'FAIL';
    return '$status (frames=${summary.frameCount}, '
        'build p50=${summary.build.p50Ms.toStringAsFixed(2)}ms '
        'p95=${summary.build.p95Ms.toStringAsFixed(2)}ms '
        'p99=${summary.build.p99Ms.toStringAsFixed(2)}ms '
        '[budget ${budget.maxBuildP95Ms.toStringAsFixed(1)}ms], '
        'raster p50=${summary.raster.p50Ms.toStringAsFixed(2)}ms '
        'p95=${summary.raster.p95Ms.toStringAsFixed(2)}ms '
        'p99=${summary.raster.p99Ms.toStringAsFixed(2)}ms '
        '[budget ${budget.maxRasterP95Ms.toStringAsFixed(1)}ms])';
  }

  /// Serializes the complete evaluation for JSON reporting.
  Map<String, dynamic> toJson() => {
    'passed': passed,
    'violations': violations,
    'summary': summary.toJson(),
    'budget': budget.toJson(),
  };
}
