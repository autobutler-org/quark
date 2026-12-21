package videoperf

import (
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func f64Ptr(v float64) *float64 { return &v }
func u64Ptr(v uint64) *uint64   { return &v }

func TestPercentileAndSummarizeLatencies(t *testing.T) {
	samples := make([]time.Duration, 100)
	for i := range 100 {
		// Unsorted input to ensure Percentile does not assume pre-sorted data.
		samples[i] = time.Duration(100-i) * time.Millisecond
	}

	if got := Percentile(samples, 50); got != 50*time.Millisecond {
		t.Errorf("p50 = %s, want 50ms", got)
	}
	if got := Percentile(samples, 95); got != 95*time.Millisecond {
		t.Errorf("p95 = %s, want 95ms", got)
	}
	if got := Percentile(samples, 99); got != 99*time.Millisecond {
		t.Errorf("p99 = %s, want 99ms", got)
	}
	// Verify input slice was not mutated.
	if samples[0] != 100*time.Millisecond {
		t.Errorf("Percentile mutated input slice: samples[0] = %s", samples[0])
	}

	summary := SummarizeLatencies(samples)
	if summary.Count != 100 || summary.MinMs != 1 || summary.P50Ms != 50 ||
		summary.P95Ms != 95 || summary.P99Ms != 99 || summary.MaxMs != 100 {
		t.Errorf("unexpected summary: %+v", summary)
	}

	if empty := SummarizeLatencies(nil); empty.Count != 0 || empty.P95Ms != 0 {
		t.Errorf("unexpected empty summary: %+v", empty)
	}
}

func TestCurrentRSSAndOpenFDCount(t *testing.T) {
	rss, err := CurrentRSSBytes()
	if err != nil {
		t.Fatalf("CurrentRSSBytes: %v", err)
	}
	if rss == 0 {
		t.Error("expected non-zero RSS")
	}

	fds, source, err := OpenFDCount()
	if err != nil {
		t.Fatalf("OpenFDCount(%s): %v", source, err)
	}
	if source != "unsupported" && fds <= 0 {
		t.Errorf("OpenFDCount(%s) = %d, want > 0", source, fds)
	}
}

func healthyReport() Report {
	return Report{
		SchemaVersion: 1,
		Environment: Environment{
			Timestamp:       "2026-12-17T08:00:00Z",
			GoVersion:       "go1.25.0",
			GOOS:            "linux",
			GOARCH:          "arm64",
			NumCPU:          4,
			TotalRAMBytes:   4 << 30,
			GoMemLimitBytes: 2400 << 20,
		},
		Probe: []ProbeCaseResult{
			{
				Name:             "mp4_faststart_2gib",
				FileSizeBytes:    DefaultLargeFileSize,
				AllocatedBytes:   2 << 20,
				Latency:          LatencySummary{Count: 10, P50Ms: 3, P95Ms: 5, P99Ms: 6},
				BytesReadMax:     64 << 10,
				HeaderBoundBytes: 1 << 20,
				PeakRSSBytes:     60 << 20,
			},
			{
				Name:             "mp4_moov_end_2gib",
				FileSizeBytes:    DefaultLargeFileSize,
				AllocatedBytes:   2 << 20,
				Latency:          LatencySummary{Count: 10, P50Ms: 4, P95Ms: 6, P99Ms: 7},
				BytesReadMax:     64 << 10,
				HeaderBoundBytes: 1 << 20,
				PeakRSSBytes:     60 << 20,
			},
			{
				Name:             "mpegts_2gib",
				FileSizeBytes:    DefaultLargeFileSize,
				AllocatedBytes:   4 << 20,
				Latency:          LatencySummary{Count: 10, P50Ms: 12, P95Ms: 18, P99Ms: 20},
				BytesReadMax:     4 << 20,
				HeaderBoundBytes: 8<<20 + 256<<10,
				PeakRSSBytes:     65 << 20,
			},
		},
		ThumbnailBurst: []ThumbnailLevelResult{
			{
				Concurrency:           4,
				Requests:              12,
				Status200:             12,
				Status503:             0,
				OtherErrors:           0,
				VideoSemCap:           2,
				MaxObservedConcurrent: 2,
				ColdLatency:           LatencySummary{Count: 12, P50Ms: 40, P95Ms: 50, P99Ms: 55},
				WarmLatency:           LatencySummary{Count: 12, P50Ms: 1, P95Ms: 2, P99Ms: 3},
				CacheSpeedupRatio:     25.0,
				PeakRSSBytes:          80 << 20,
			},
		},
		TrimConcurrent: TrimConcurrentResult{
			SourceSizeBytes:      DefaultLargeFileSize,
			TrimRuns:             20,
			TrimDurationMs:       200,
			TrimOutputBytes:      6 << 20,
			ProgressSamples:      12,
			ProgressMonotonic:    true,
			IdleHealthLatency:    LatencySummary{Count: 20, P95Ms: 10},
			IdleMetaLatency:      LatencySummary{Count: 20, P95Ms: 10},
			DuringHealthLatency:  LatencySummary{Count: 20, P95Ms: 15},
			DuringMetaLatency:    LatencySummary{Count: 20, P95Ms: 16},
			HealthP95Ratio:       1.5,
			MetaP95Ratio:         1.6,
			CancelStoppedCleanly: true,
			CancelDurationMs:     15,
			CancelLeftNoOutput:   true,
			PeakRSSBytes:         90 << 20,
		},
		Soak: SoakResult{
			Operations:       100,
			MetadataOps:      60,
			ThumbnailOps:     30,
			TrimOps:          10,
			GoroutinesBefore: 24,
			GoroutinesAfter:  26,
			GoroutinesDelta:  2,
			RSSBeforeBytes:   80 << 20,
			RSSAfterBytes:    84 << 20,
			RSSGrowthPercent: 5.0,
			FDsBefore:        30,
			FDsAfter:         30,
			FDsDelta:         0,
			FDSource:         "/proc/self/fd",
			PeakRSSBytes:     95 << 20,
		},
		PeakRSSBytes: 95 << 20,
	}
}

func populatedBaseline() Baseline {
	return Baseline{
		SchemaVersion: 1,
		TargetArch:    "arm64",
		Status:        "active",
		Probe: map[string]MetricBaseline{
			"mp4_faststart_2gib": {P95Ms: f64Ptr(5.0), PeakRSSBytes: u64Ptr(60 << 20)},
			"mp4_moov_end_2gib":  {P95Ms: f64Ptr(6.0), PeakRSSBytes: u64Ptr(60 << 20)},
			"mpegts_2gib":        {P95Ms: f64Ptr(18.0), PeakRSSBytes: u64Ptr(65 << 20)},
		},
		ThumbnailBurst: map[string]MetricBaseline{
			"c4": {P95Ms: f64Ptr(50.0), PeakRSSBytes: u64Ptr(80 << 20)},
		},
		TrimConcurrent: MetricBaseline{P95Ms: f64Ptr(200.0), PeakRSSBytes: u64Ptr(90 << 20)},
		OverallPeakRSS: u64Ptr(100 << 20),
	}
}

func TestEvaluateGatePassAndFailureModes(t *testing.T) {
	cfg := DefaultGateConfig(true)

	t.Run("passes healthy report against populated baseline", func(t *testing.T) {
		got := EvaluateGate(healthyReport(), populatedBaseline(), cfg)
		if !got.Passed || len(got.Violations) != 0 {
			t.Fatalf("expected pass, got %+v", got)
		}
		if got.BaselineStatus != "compared" {
			t.Errorf("BaselineStatus = %q, want compared", got.BaselineStatus)
		}
	})

	t.Run("passes with uninitialized baseline on first run", func(t *testing.T) {
		b, err := LoadBaseline(filepath.Join("baseline_arm64.json"))
		if err != nil {
			t.Fatalf("LoadBaseline: %v", err)
		}
		if b.HasPopulatedMetrics() {
			t.Fatal("committed template baseline_arm64.json should start uninitialized")
		}
		got := EvaluateGate(healthyReport(), b, cfg)
		if !got.Passed || got.BaselineStatus != "uninitialized" {
			t.Fatalf("expected pass with uninitialized status, got %+v", got)
		}
	})

	// Clips of a few KB decode in milliseconds, so under a burst the ratio
	// measures request overhead rather than the cache (#5212).
	t.Run("ignores the speedup ratio of a concurrent burst", func(t *testing.T) {
		r := healthyReport()
		r.ThumbnailBurst[0].CacheSpeedupRatio = 2.1
		if got := EvaluateGate(r, populatedBaseline(), cfg); !got.Passed {
			t.Fatalf("expected pass, got %+v", got.Violations)
		}
	})

	cases := []struct {
		name       string
		mutate     func(*Report)
		wantMetric string
	}{
		{
			name: "p95 regression over 20 percent fails",
			mutate: func(r *Report) {
				// baseline is 5.0ms -> >6.0ms (>20%) must fail.
				r.Probe[0].Latency.P95Ms = 6.5
			},
			wantMetric: "baseline_p95",
		},
		{
			name: "peak RSS regression over 25 percent fails",
			mutate: func(r *Report) {
				// baseline overall is 100 MiB -> >125 MiB (>25%) must fail.
				r.PeakRSSBytes = 130 << 20
			},
			wantMetric: "baseline_rss",
		},
		{
			name: "probe header read bound exceeded fails",
			mutate: func(r *Report) {
				r.Probe[0].BytesReadMax = 2 << 20
			},
			wantMetric: "bytes_read",
		},
		{
			name: "peak RSS over Go soft limit fails",
			mutate: func(r *Report) {
				r.Environment.GoMemLimitBytes = 80 << 20
			},
			wantMetric: "peak_rss",
		},
		{
			name: "thumbnail 503 storm fails",
			mutate: func(r *Report) {
				r.ThumbnailBurst[0].Status503 = 2
			},
			wantMetric: "status_503",
		},
		{
			name: "single-request thumbnail cache speedup under 3x fails",
			mutate: func(r *Report) {
				r.ThumbnailBurst[0].Concurrency = 1
				r.ThumbnailBurst[0].WarmLatency.P95Ms = 20
				r.ThumbnailBurst[0].CacheSpeedupRatio = 2.5
			},
			wantMetric: "cache_speedup",
		},
		{
			name: "warm thumbnail p95 over the ceiling fails",
			mutate: func(r *Report) {
				r.ThumbnailBurst[0].WarmLatency.P95Ms = MaxWarmThumbnailP95Ms + 1
			},
			wantMetric: "warm_p95",
		},
		{
			name: "warm thumbnail waiting on the video semaphore fails",
			mutate: func(r *Report) {
				r.ThumbnailBurst[0].WarmBlocked = 1
			},
			wantMetric: "warm_semaphore",
		},
		{
			name: "concurrent trim API p95 over 2x idle fails",
			mutate: func(r *Report) {
				r.TrimConcurrent.DuringMetaLatency.P95Ms = 25
				r.TrimConcurrent.MetaP95Ratio = 2.5
			},
			wantMetric: "metadata_p95_ratio",
		},
		{
			name: "non-monotonic trim progress fails",
			mutate: func(r *Report) {
				r.TrimConcurrent.ProgressMonotonic = false
			},
			wantMetric: "progress_monotonic",
		},
		{
			name: "trim cancellation failure fails",
			mutate: func(r *Report) {
				r.TrimConcurrent.CancelStoppedCleanly = false
			},
			wantMetric: "cancel",
		},
		{
			name: "soak FD leak fails",
			mutate: func(r *Report) {
				r.Soak.FDsAfter = 32
				r.Soak.FDsDelta = 2
			},
			wantMetric: "fd_leak",
		},
		{
			name: "soak goroutine growth fails",
			mutate: func(r *Report) {
				r.Soak.GoroutinesAfter = 50
				r.Soak.GoroutinesDelta = 26
			},
			wantMetric: "goroutines",
		},
		{
			name: "soak post-GC RSS growth over 10 percent fails",
			mutate: func(r *Report) {
				r.Soak.RSSBeforeBytes = 100 << 20
				r.Soak.RSSAfterBytes = 120 << 20
				r.Soak.RSSGrowthPercent = 20.0
			},
			wantMetric: "rss_growth",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			r := healthyReport()
			tc.mutate(&r)
			got := EvaluateGate(r, populatedBaseline(), cfg)
			if got.Passed {
				t.Fatalf("expected gate failure for %s, but gate passed", tc.name)
			}
			found := false
			for _, v := range got.Violations {
				if v.Metric == tc.wantMetric {
					found = true
					break
				}
			}
			if !found {
				t.Fatalf("expected violation metric %q, got %+v", tc.wantMetric, got.Violations)
			}
		})
	}
}

func TestRenderMarkdown(t *testing.T) {
	r := healthyReport()
	r.Gate = EvaluateGate(r, populatedBaseline(), DefaultGateConfig(true))
	md := RenderMarkdown(r)

	for _, want := range []string{
		"## ARM64 Video Performance Summary (PASS)",
		"### Scenario A: Probe / Metadata (>= 2 GiB Containers)",
		"### Scenario B: Thumbnail Burst (AV1 / VP8)",
		"### Scenario C: 10s Trim + Concurrent API + Cancellation",
		"### Scenario D: Soak-Lite (100 Mixed Operations)",
		"`mp4_faststart_2gib`",
		"`mpegts_2gib`",
		"25.0x",
	} {
		if !strings.Contains(md, want) {
			t.Errorf("RenderMarkdown missing %q\nfull output:\n%s", want, md)
		}
	}
}
