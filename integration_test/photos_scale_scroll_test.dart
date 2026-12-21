import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/frame_timing_budget.dart';
import '../test/support/photos_scale_scroll_harness.dart';

/// How many synthetic photos the real-engine scale test scrolls through.
/// Defaults to 10,000 for nightly runs (#4670); override with
/// `--dart-define=PHOTOS_SCALE_COUNT=<n>` for quick local smoke runs.
const _count = int.fromEnvironment('PHOTOS_SCALE_COUNT', defaultValue: 10000);

/// Number of bottom-and-back fling rounds.
const _rounds = int.fromEnvironment(
  'PHOTOS_SCALE_ROUNDS',
  defaultValue: PhotosScaleScrollHarness.defaultRounds,
);

/// Optional p95 frame-timing budget overrides in milliseconds.
///
/// Defaults come from [FrameTimingBudget.headlessCi] for a profile build and
/// [FrameTimingBudget.debugSimulator] for a debug one, which is all an iOS
/// Simulator runs; both are sized for shared CI runners. For local
/// hardware-accelerated device testing, tighten to 60 fps targets
/// ([FrameTimingBudget.device]: 16 / 16 / 32 ms) via `--dart-define`.
const _buildP95BudgetRaw = String.fromEnvironment(
  'PHOTOS_SCALE_BUILD_P95_BUDGET_MS',
);
const _rasterP95BudgetRaw = String.fromEnvironment(
  'PHOTOS_SCALE_RASTER_P95_BUDGET_MS',
);
const _totalP95BudgetRaw = String.fromEnvironment(
  'PHOTOS_SCALE_TOTAL_P95_BUDGET_MS',
);

double _parseBudgetMs(String raw, double fallback) {
  if (raw.isEmpty) return fallback;
  final parsed = double.tryParse(raw);
  if (parsed == null || parsed <= 0) {
    throw ArgumentError.value(raw, 'budget', 'Expected a positive number');
  }
  return parsed;
}

const _defaultBudget = kDebugMode
    ? FrameTimingBudget.debugSimulator
    : FrameTimingBudget.headlessCi;

FrameTimingBudget _resolveBudget() => FrameTimingBudget(
  maxBuildP95Ms: _parseBudgetMs(
    _buildP95BudgetRaw,
    _defaultBudget.maxBuildP95Ms,
  ),
  maxRasterP95Ms: _parseBudgetMs(
    _rasterP95BudgetRaw,
    _defaultBudget.maxRasterP95Ms,
  ),
  maxTotalP95Ms: _parseBudgetMs(
    _totalP95BudgetRaw,
    _defaultBudget.maxTotalP95Ms!,
  ),
);

String _platformLabel() => kIsWeb ? 'chrome' : defaultTargetPlatform.name;

/// Real-engine 10,000-photo scroll integration test for Chrome web and iOS
/// (#4670).
///
/// Reuses [PhotosScaleScrollHarness] for the seeded library, cache limits,
/// fling sequence, and tile/header/pagination assertions, while collecting
/// real engine [FrameTiming] samples during the flings and enforcing the p95
/// frame-time budget.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  final harness = PhotosScaleScrollHarness(
    count: _count,
    rounds: _rounds,
    liveEngine: true,
  );
  final budget = _resolveBudget();
  final platform = _platformLabel();

  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(PhotosScaleScrollHarness.installChannelMocks);
  tearDownAll(PhotosScaleScrollHarness.uninstallChannelMocks);

  testWidgets(
    '$platform: $_count photos flung to the bottom and back $_rounds times '
    'with zero black/wrong tiles and p95 frame time within budget',
    (tester) async {
      final samples = <FrameTimingSample>[];
      void onTimings(List<FrameTiming> timings) {
        for (final timing in timings) {
          samples.add(
            FrameTimingSample(
              build: timing.buildDuration,
              raster: timing.rasterDuration,
            ),
          );
        }
      }

      PhotosScaleScrollResult? result;
      String? failure;
      try {
        result = await harness.run(
          tester,
          label: platform,
          onFlingStart: () async {
            // Let any startup FrameTiming batch drain before recording scroll
            // frames.
            await Future<void>.delayed(const Duration(seconds: 1));
            WidgetsBinding.instance.addTimingsCallback(onTimings);
          },
          onFlingEnd: () async {
            // Wait for the engine to flush its final batched FrameTimings.
            await Future<void>.delayed(const Duration(milliseconds: 1500));
            WidgetsBinding.instance.removeTimingsCallback(onTimings);
          },
        );
      } catch (error, stack) {
        // Profile builds strip `FlutterErrorDetails.toString()` to nothing, so
        // the driver's "Failure Details" are empty there. Carry the text in the
        // report instead.
        failure = '$error\n$stack';
        debugPrint('PHOTOS_SCALE_FAILURE=$failure');
        rethrow;
      } finally {
        final summary = FrameTimingSummary.fromSamples(samples);
        final evaluation = budget.evaluate(summary);
        final report = <String, dynamic>{
          'platform': platform,
          if (result != null) 'run': result.toJson(),
          'error': ?failure,
          'frameTimings': evaluation.toJson(),
        };
        binding.reportData = <String, dynamic>{'photos_scale_scroll': report};
        debugPrint('PHOTOS_SCALE_REPORT_SUMMARY=${evaluation.formatSummary()}');
        debugPrint('PHOTOS_SCALE_REPORT_JSON=${jsonEncode(report)}');
      }

      final evaluation = budget.evaluate(
        FrameTimingSummary.fromSamples(samples),
      );
      expect(
        evaluation.passed,
        isTrue,
        reason:
            'Frame timing budget exceeded on $platform: '
            '${evaluation.formatSummary()} — '
            '${evaluation.violations.join('; ')}',
      );
    },
  );
}
