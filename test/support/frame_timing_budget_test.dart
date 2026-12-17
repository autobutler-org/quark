import 'package:flutter_test/flutter_test.dart';

import 'frame_timing_budget.dart';

void main() {
  group('FrameTimingPercentiles', () {
    test('returns zeros for an empty sequence', () {
      final p = FrameTimingPercentiles.compute(const []);
      expect(p.p50Ms, 0);
      expect(p.p95Ms, 0);
      expect(p.p99Ms, 0);
      expect(p.maxMs, 0);
      expect(p.meanMs, 0);
    });

    test('computes nearest-rank p50, p95, p99, max, and mean', () {
      // 1..100 ms in reverse order to verify sorting.
      final durations = [
        for (var ms = 100; ms >= 1; ms--) Duration(milliseconds: ms),
      ];
      final p = FrameTimingPercentiles.compute(durations);
      expect(p.p50Ms, 50.0);
      expect(p.p95Ms, 95.0);
      expect(p.p99Ms, 99.0);
      expect(p.maxMs, 100.0);
      expect(p.meanMs, closeTo(50.5, 0.001));
    });

    test('handles single-sample and sub-millisecond durations', () {
      final p = FrameTimingPercentiles.compute(const [
        Duration(microseconds: 1250),
      ]);
      expect(p.p50Ms, 1.25);
      expect(p.p95Ms, 1.25);
      expect(p.p99Ms, 1.25);
      expect(p.maxMs, 1.25);
      expect(p.meanMs, 1.25);
    });
  });

  group('FrameTimingBudget', () {
    test('passes when build, raster, and total p95 are within budget', () {
      final samples = [
        for (var i = 1; i <= 100; i++)
          FrameTimingSample(
            build: Duration(microseconds: i * 100), // p95 = 9.5 ms
            raster: Duration(microseconds: i * 120), // p95 = 11.4 ms
          ),
      ];
      final summary = FrameTimingSummary.fromSamples(samples);
      const budget = FrameTimingBudget(
        maxBuildP95Ms: 10.0,
        maxRasterP95Ms: 12.0,
        maxTotalP95Ms: 22.0,
      );
      final eval = budget.evaluate(summary);
      expect(eval.passed, isTrue);
      expect(eval.violations, isEmpty);
      expect(eval.formatSummary(), startsWith('PASS (frames=100,'));
      final json = eval.toJson();
      expect(json['passed'], isTrue);
      expect((json['summary'] as Map<String, dynamic>)['frameCount'], 100);
    });

    test('fails when build or raster p95 exceeds budget', () {
      final samples = [
        for (var i = 0; i < 94; i++)
          const FrameTimingSample(
            build: Duration(milliseconds: 5),
            raster: Duration(milliseconds: 5),
          ),
        for (var i = 0; i < 6; i++)
          const FrameTimingSample(
            build: Duration(milliseconds: 60),
            raster: Duration(milliseconds: 55),
          ),
      ];
      final summary = FrameTimingSummary.fromSamples(samples);
      final eval = FrameTimingBudget.headlessCi.evaluate(summary);
      expect(eval.passed, isFalse);
      expect(eval.violations, hasLength(3));
      expect(eval.violations[0], contains('build p95'));
      expect(eval.violations[1], contains('raster p95'));
      expect(eval.violations[2], contains('total p95'));
      expect(eval.formatSummary(), startsWith('FAIL (frames=100,'));
    });

    test('fails when fewer than minFrameCount frames were recorded', () {
      final summary = FrameTimingSummary.fromSamples(const []);
      final eval = FrameTimingBudget.headlessCi.evaluate(summary);
      expect(eval.passed, isFalse);
      expect(eval.violations, hasLength(1));
      expect(eval.violations.first, contains('recorded 0 frames'));
    });

    test('skips total check when maxTotalP95Ms is omitted', () {
      final summary = FrameTimingSummary.fromSamples(const [
        FrameTimingSample(
          build: Duration(milliseconds: 14),
          raster: Duration(milliseconds: 14),
        ),
      ]);
      const budget = FrameTimingBudget(
        maxBuildP95Ms: 16.0,
        maxRasterP95Ms: 16.0,
      );
      final eval = budget.evaluate(summary);
      expect(eval.passed, isTrue);
      expect(budget.toJson().containsKey('maxTotalP95Ms'), isFalse);
    });
  });
}
