package videoperf

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"slices"
	"strings"
	"sync/atomic"
	"time"

	"github.com/shirou/gopsutil/v4/process"
)

// Default regression gate thresholds from #3414.
const (
	// MaxP95RegressionRatio fails when p95 latency regresses > 20% vs baseline.
	MaxP95RegressionRatio = 0.20
	// MaxRSSRegressionRatio fails when peak RSS regresses > 25% vs baseline.
	MaxRSSRegressionRatio = 0.25
	// MinThumbnailCacheSpeedup requires warm cache-hit p95 to be at least 3x
	// faster than cold cache p95 when requests come one at a time. The corpus
	// clips decode in about 8 ms and a request costs 1 to 2 ms however it is
	// answered, so the ARM64 runner measures only 5.2x to 6.8x. In a concurrent
	// burst the ratio measures request overhead; MaxWarmThumbnailP95Ms and the
	// semaphore check cover those (#5212).
	MinThumbnailCacheSpeedup = 3.0
	// MaxWarmThumbnailP95Ms bounds warm cache-hit p95 at every concurrency. The
	// ARM64 runner measures up to 4 ms, at 8 concurrent requests.
	MaxWarmThumbnailP95Ms = 10.0
	// MinIdleLatencyFloorMs is the least idle p95 the trim multiplier applies
	// to, so sub-millisecond jitter is not a failure. The ARM64 runner measures
	// 1 to 2 ms idle and up to 3.1 ms during trims, against the 6 ms this allows.
	MinIdleLatencyFloorMs = 3.0
	// MaxTrimAPILatencyMultiplier requires health and metadata p95 while trims
	// run to stay within 2x their p95 under the same API load without a trim.
	MaxTrimAPILatencyMultiplier = 2.0
	// MaxSoakRSSGrowthPercent requires post-GC RSS after soak to stay within
	// +10% of the settled pre-soak baseline.
	MaxSoakRSSGrowthPercent = 10.0
	// MinSoakRSSNoiseFloorBytes absorbs small Go runtime heap span granularity
	// on tiny test processes without hiding sustained leaks.
	MinSoakRSSNoiseFloorBytes uint64 = 8 << 20
	// MaxSoakGoroutineGrowth bounds net goroutine growth after soak drain.
	MaxSoakGoroutineGrowth = 8
	// MaxSoakFDLeak requires zero net open file descriptor growth after soak.
	MaxSoakFDLeak = 0
)

// LatencySummary summarizes a distribution of request latencies in milliseconds.
type LatencySummary struct {
	Count  int     `json:"count"`
	MinMs  float64 `json:"minMs"`
	P50Ms  float64 `json:"p50Ms"`
	P95Ms  float64 `json:"p95Ms"`
	P99Ms  float64 `json:"p99Ms"`
	MaxMs  float64 `json:"maxMs"`
	MeanMs float64 `json:"meanMs"`
}

// Percentile returns the p-th percentile (0 < p <= 100) from samples using the
// nearest-rank method without mutating samples.
func Percentile(samples []time.Duration, p float64) time.Duration {
	if len(samples) == 0 {
		return 0
	}
	cp := slices.Clone(samples)
	slices.Sort(cp)
	return percentileSorted(cp, p)
}

func percentileSorted(sorted []time.Duration, p float64) time.Duration {
	if len(sorted) == 0 {
		return 0
	}
	if p <= 0 {
		return sorted[0]
	}
	if p >= 100 {
		return sorted[len(sorted)-1]
	}
	rank := int(math.Ceil((p / 100.0) * float64(len(sorted))))
	idx := max(0, min(rank-1, len(sorted)-1))
	return sorted[idx]
}

// SummarizeLatencies computes min, p50, p95, p99, max, and mean latency in ms.
func SummarizeLatencies(samples []time.Duration) LatencySummary {
	if len(samples) == 0 {
		return LatencySummary{}
	}
	cp := slices.Clone(samples)
	slices.Sort(cp)
	var sum float64
	for _, d := range cp {
		sum += durationMs(d)
	}
	return LatencySummary{
		Count:  len(cp),
		MinMs:  round3(durationMs(cp[0])),
		P50Ms:  round3(durationMs(percentileSorted(cp, 50))),
		P95Ms:  round3(durationMs(percentileSorted(cp, 95))),
		P99Ms:  round3(durationMs(percentileSorted(cp, 99))),
		MaxMs:  round3(durationMs(cp[len(cp)-1])),
		MeanMs: round3(sum / float64(len(cp))),
	}
}

func durationMs(d time.Duration) float64 {
	return float64(d) / float64(time.Millisecond)
}

func round3(v float64) float64 {
	return math.Round(v*1000) / 1000
}

// CurrentRSSBytes returns the current process resident set size in bytes.
func CurrentRSSBytes() (uint64, error) {
	proc, err := process.NewProcess(int32(os.Getpid()))
	if err != nil {
		return 0, fmt.Errorf("open self process: %w", err)
	}
	info, err := proc.MemoryInfo()
	if err != nil {
		return 0, fmt.Errorf("read process memory info: %w", err)
	}
	return info.RSS, nil
}

// RSSMonitor periodically samples CurrentRSSBytes and records the peak RSS.
type RSSMonitor struct {
	peak atomic.Uint64
	stop chan struct{}
	done chan struct{}
}

// StartRSSMonitor launches a background RSS sampler at interval.
func StartRSSMonitor(interval time.Duration) *RSSMonitor {
	if interval <= 0 {
		interval = 10 * time.Millisecond
	}
	m := &RSSMonitor{
		stop: make(chan struct{}),
		done: make(chan struct{}),
	}
	m.sample()
	go func() {
		defer close(m.done)
		ticker := time.NewTicker(interval)
		defer ticker.Stop()
		for {
			select {
			case <-ticker.C:
				m.sample()
			case <-m.stop:
				m.sample()
				return
			}
		}
	}()
	return m
}

func (m *RSSMonitor) sample() {
	rss, err := CurrentRSSBytes()
	if err != nil {
		return
	}
	for {
		cur := m.peak.Load()
		if rss <= cur {
			return
		}
		if m.peak.CompareAndSwap(cur, rss) {
			return
		}
	}
}

// Peak returns the highest RSS observed so far in bytes.
func (m *RSSMonitor) Peak() uint64 {
	return m.peak.Load()
}

// Stop stops the sampler goroutine and returns the peak RSS observed in bytes.
func (m *RSSMonitor) Stop() uint64 {
	close(m.stop)
	<-m.done
	return m.peak.Load()
}

// Environment describes the host and runtime limits for a benchmark run.
type Environment struct {
	Timestamp       string `json:"timestamp"`
	CommitSHA       string `json:"commitSha,omitempty"`
	GoVersion       string `json:"goVersion"`
	GOOS            string `json:"goos"`
	GOARCH          string `json:"goarch"`
	NumCPU          int    `json:"numCpu"`
	TotalRAMBytes   uint64 `json:"totalRamBytes"`
	GoMemLimitBytes int64  `json:"goMemLimitBytes"`
}

// ProbeCaseResult captures Scenario A metrics for one >= 2 GiB video fixture.
type ProbeCaseResult struct {
	Name             string         `json:"name"`
	FileSizeBytes    int64          `json:"fileSizeBytes"`
	AllocatedBytes   int64          `json:"allocatedBytes"`
	Latency          LatencySummary `json:"latency"`
	BytesReadMax     int64          `json:"bytesReadMax"`
	HeaderBoundBytes int64          `json:"headerBoundBytes"`
	PeakRSSBytes     uint64         `json:"peakRssBytes"`
}

// ThumbnailLevelResult captures Scenario B metrics at one burst concurrency.
type ThumbnailLevelResult struct {
	Concurrency           int            `json:"concurrency"`
	Requests              int            `json:"requests"`
	Status200             int            `json:"status200"`
	Status503             int            `json:"status503"`
	OtherErrors           int            `json:"otherErrors"`
	VideoSemCap           int            `json:"videoSemCap"`
	MaxObservedConcurrent int            `json:"maxObservedConcurrent"`
	ColdLatency           LatencySummary `json:"coldLatency"`
	WarmLatency           LatencySummary `json:"warmLatency"`
	CacheSpeedupRatio     float64        `json:"cacheSpeedupRatio"`
	// WarmBlocked counts warm requests not served while every video semaphore
	// slot was held, which a cache hit never needs.
	WarmBlocked  int    `json:"warmBlocked"`
	PeakRSSBytes uint64 `json:"peakRssBytes"`
}

// TrimConcurrentResult captures Scenario C metrics (10s trim + concurrent API +
// cancellation verification).
type TrimConcurrentResult struct {
	SourceSizeBytes int64 `json:"sourceSizeBytes"`
	// TrimRuns is how many trims ran back to back while the API was sampled,
	// and TrimDurationMs their p95 wall time.
	TrimRuns             int            `json:"trimRuns"`
	TrimDurationMs       float64        `json:"trimDurationMs"`
	TrimOutputBytes      int64          `json:"trimOutputBytes"`
	ProgressSamples      int            `json:"progressSamples"`
	ProgressMonotonic    bool           `json:"progressMonotonic"`
	IdleHealthLatency    LatencySummary `json:"idleHealthLatency"`
	IdleMetaLatency      LatencySummary `json:"idleMetaLatency"`
	DuringHealthLatency  LatencySummary `json:"duringHealthLatency"`
	DuringMetaLatency    LatencySummary `json:"duringMetaLatency"`
	HealthP95Ratio       float64        `json:"healthP95Ratio"`
	MetaP95Ratio         float64        `json:"metaP95Ratio"`
	CancelStoppedCleanly bool           `json:"cancelStoppedCleanly"`
	CancelDurationMs     float64        `json:"cancelDurationMs"`
	CancelLeftNoOutput   bool           `json:"cancelLeftNoOutput"`
	PeakRSSBytes         uint64         `json:"peakRssBytes"`
}

// SoakResult captures Scenario D metrics across 100 mixed operations.
type SoakResult struct {
	Operations       int     `json:"operations"`
	MetadataOps      int     `json:"metadataOps"`
	ThumbnailOps     int     `json:"thumbnailOps"`
	TrimOps          int     `json:"trimOps"`
	GoroutinesBefore int     `json:"goroutinesBefore"`
	GoroutinesAfter  int     `json:"goroutinesAfter"`
	GoroutinesDelta  int     `json:"goroutinesDelta"`
	RSSBeforeBytes   uint64  `json:"rssBeforeBytes"`
	RSSAfterBytes    uint64  `json:"rssAfterBytes"`
	RSSGrowthPercent float64 `json:"rssGrowthPercent"`
	FDsBefore        int     `json:"fdsBefore"`
	FDsAfter         int     `json:"fdsAfter"`
	FDsDelta         int     `json:"fdsDelta"`
	FDSource         string  `json:"fdSource"`
	PeakRSSBytes     uint64  `json:"peakRssBytes"`
}

// GateViolation records one failed threshold or invariant check.
type GateViolation struct {
	Scenario string `json:"scenario"`
	Metric   string `json:"metric"`
	Message  string `json:"message"`
}

// GateResult captures the overall pass/fail outcome for a Report.
type GateResult struct {
	Passed           bool            `json:"passed"`
	BaselineEnforced bool            `json:"baselineEnforced"`
	BaselineStatus   string          `json:"baselineStatus"`
	Violations       []GateViolation `json:"violations"`
}

// Report is the top-level structured JSON output of the video perf suite.
type Report struct {
	SchemaVersion  int                    `json:"schemaVersion"`
	Environment    Environment            `json:"environment"`
	Probe          []ProbeCaseResult      `json:"probe"`
	ThumbnailBurst []ThumbnailLevelResult `json:"thumbnailBurst"`
	TrimConcurrent TrimConcurrentResult   `json:"trimConcurrent"`
	Soak           SoakResult             `json:"soak"`
	PeakRSSBytes   uint64                 `json:"peakRssBytes"`
	Gate           GateResult             `json:"gate"`
}

// MetricBaseline holds optional p95 latency and peak RSS reference numbers.
// Nil fields indicate that a baseline has not yet been established on ARM64.
type MetricBaseline struct {
	P95Ms        *float64 `json:"p95Ms"`
	PeakRSSBytes *uint64  `json:"peakRssBytes"`
}

// Baseline is the committed ARM64 reference file (baseline_arm64.json).
type Baseline struct {
	SchemaVersion  int                       `json:"schemaVersion"`
	TargetArch     string                    `json:"targetArch"`
	Status         string                    `json:"status"`
	Notes          string                    `json:"notes,omitempty"`
	UpdatedAt      string                    `json:"updatedAt,omitempty"`
	Probe          map[string]MetricBaseline `json:"probe"`
	ThumbnailBurst map[string]MetricBaseline `json:"thumbnailBurst"`
	TrimConcurrent MetricBaseline            `json:"trimConcurrent"`
	OverallPeakRSS *uint64                   `json:"overallPeakRssBytes"`
}

// HasPopulatedMetrics reports whether any numeric baseline threshold is set.
func (b Baseline) HasPopulatedMetrics() bool {
	if b.OverallPeakRSS != nil {
		return true
	}
	if b.TrimConcurrent.P95Ms != nil || b.TrimConcurrent.PeakRSSBytes != nil {
		return true
	}
	for _, m := range b.Probe {
		if m.P95Ms != nil || m.PeakRSSBytes != nil {
			return true
		}
	}
	for _, m := range b.ThumbnailBurst {
		if m.P95Ms != nil || m.PeakRSSBytes != nil {
			return true
		}
	}
	return false
}

// LoadBaseline reads and validates a committed baseline JSON file.
func LoadBaseline(path string) (Baseline, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return Baseline{}, fmt.Errorf("read baseline %s: %w", path, err)
	}
	var b Baseline
	if err := json.Unmarshal(raw, &b); err != nil {
		return Baseline{}, fmt.Errorf("parse baseline %s: %w", path, err)
	}
	if b.SchemaVersion != 1 {
		return Baseline{}, fmt.Errorf("baseline %s: unsupported schemaVersion %d (want 1)", path, b.SchemaVersion)
	}
	if b.TargetArch == "" {
		return Baseline{}, fmt.Errorf("baseline %s: targetArch is required", path)
	}
	return b, nil
}

// GateConfig configures regression gate evaluation.
type GateConfig struct {
	EnforceBaseline             bool
	MaxP95RegressionRatio       float64
	MaxRSSRegressionRatio       float64
	MinThumbnailCacheSpeedup    float64
	MaxWarmThumbnailP95Ms       float64
	MaxTrimAPILatencyMultiplier float64
	MaxSoakRSSGrowthPercent     float64
	MinSoakRSSNoiseFloor        uint64
	MaxSoakGoroutineGrowth      int
	MaxSoakFDLeak               int
	// MinIdleLatencyFloorMs prevents noisy ratio failures when idle p95 is
	// sub-millisecond (e.g. 0.2ms -> 0.5ms is +0.3ms, not a real stall).
	MinIdleLatencyFloorMs float64
}

// DefaultGateConfig returns the #3414 threshold defaults.
func DefaultGateConfig(enforceBaseline bool) GateConfig {
	return GateConfig{
		EnforceBaseline:             enforceBaseline,
		MaxP95RegressionRatio:       MaxP95RegressionRatio,
		MaxRSSRegressionRatio:       MaxRSSRegressionRatio,
		MinThumbnailCacheSpeedup:    MinThumbnailCacheSpeedup,
		MaxWarmThumbnailP95Ms:       MaxWarmThumbnailP95Ms,
		MaxTrimAPILatencyMultiplier: MaxTrimAPILatencyMultiplier,
		MaxSoakRSSGrowthPercent:     MaxSoakRSSGrowthPercent,
		MinSoakRSSNoiseFloor:        MinSoakRSSNoiseFloorBytes,
		MaxSoakGoroutineGrowth:      MaxSoakGoroutineGrowth,
		MaxSoakFDLeak:               MaxSoakFDLeak,
		MinIdleLatencyFloorMs:       MinIdleLatencyFloorMs,
	}
}

// EvaluateGate checks all #3414 invariants and, when configured and populated,
// compares p95 latency and peak RSS against baseline.
func EvaluateGate(report Report, baseline Baseline, cfg GateConfig) GateResult {
	res := GateResult{
		Passed:           true,
		BaselineEnforced: cfg.EnforceBaseline,
		BaselineStatus:   "not_enforced",
		Violations:       []GateViolation{},
	}
	fail := func(scenario, metric, msg string) {
		res.Passed = false
		res.Violations = append(res.Violations, GateViolation{
			Scenario: scenario,
			Metric:   metric,
			Message:  msg,
		})
	}

	// Global Go soft memory limit check when active.
	if report.Environment.GoMemLimitBytes > 0 && report.PeakRSSBytes > uint64(report.Environment.GoMemLimitBytes) {
		fail("overall", "peak_rss", fmt.Sprintf("peak RSS %s exceeded Go soft memory limit %s",
			formatBytes(report.PeakRSSBytes), formatBytes(uint64(report.Environment.GoMemLimitBytes))))
	}

	// Scenario A: Probe on >= 2 GiB containers.
	for _, p := range report.Probe {
		if p.HeaderBoundBytes > 0 && p.BytesReadMax > p.HeaderBoundBytes {
			fail("probe:"+p.Name, "bytes_read", fmt.Sprintf("read %s (> header bound %s; possible full scan)",
				formatBytes(uint64(max(p.BytesReadMax, 0))), formatBytes(uint64(p.HeaderBoundBytes))))
		}
		if report.Environment.GoMemLimitBytes > 0 && p.PeakRSSBytes > uint64(report.Environment.GoMemLimitBytes) {
			fail("probe:"+p.Name, "peak_rss", fmt.Sprintf("peak RSS %s exceeded Go memory limit %s",
				formatBytes(p.PeakRSSBytes), formatBytes(uint64(report.Environment.GoMemLimitBytes))))
		}
	}

	// Scenario B: Thumbnail bursts.
	for _, level := range report.ThumbnailBurst {
		label := fmt.Sprintf("thumbnail:c%d", level.Concurrency)
		if level.Status503 > 0 {
			fail(label, "status_503", fmt.Sprintf("observed %d HTTP 503 responses (semaphore storm)", level.Status503))
		}
		if level.OtherErrors > 0 {
			fail(label, "errors", fmt.Sprintf("observed %d non-200 error responses", level.OtherErrors))
		}
		if level.VideoSemCap > 0 && level.MaxObservedConcurrent > level.VideoSemCap {
			fail(label, "semaphore_cap", fmt.Sprintf("observed %d concurrent video decodes (> semaphore cap %d)",
				level.MaxObservedConcurrent, level.VideoSemCap))
		}
		if level.WarmBlocked > 0 {
			fail(label, "warm_semaphore", fmt.Sprintf("%d warm requests were not served while the video semaphore was full", level.WarmBlocked))
		}
		if cfg.MaxWarmThumbnailP95Ms > 0 && level.WarmLatency.P95Ms > cfg.MaxWarmThumbnailP95Ms {
			fail(label, "warm_p95", fmt.Sprintf("warm cache p95 %.3fms exceeded %.1fms ceiling",
				level.WarmLatency.P95Ms, cfg.MaxWarmThumbnailP95Ms))
		}
		if level.Concurrency == 1 && level.WarmLatency.Count > 0 && level.ColdLatency.Count > 0 && cfg.MinThumbnailCacheSpeedup > 0 {
			if level.CacheSpeedupRatio < cfg.MinThumbnailCacheSpeedup {
				fail(label, "cache_speedup", fmt.Sprintf("warm cache speedup %.2fx < %.1fx minimum (cold p95=%.3fms, warm p95=%.3fms)",
					level.CacheSpeedupRatio, cfg.MinThumbnailCacheSpeedup, level.ColdLatency.P95Ms, level.WarmLatency.P95Ms))
			}
		}
	}

	// Scenario C: Trim + concurrent API + cancellation.
	tr := report.TrimConcurrent
	if tr.TrimOutputBytes > 0 || tr.ProgressSamples > 0 || tr.IdleHealthLatency.Count > 0 {
		if !tr.ProgressMonotonic {
			fail("trim", "progress_monotonic", "trim progress was not monotonic in [0, 1]")
		}
		if !tr.CancelStoppedCleanly {
			fail("trim", "cancel", "canceled trim job did not stop cleanly")
		}
		if !tr.CancelLeftNoOutput {
			fail("trim", "cancel_cleanup", "canceled trim job left an output file behind")
		}
		checkAPIRatio := func(metric string, idleP95, duringP95 float64) {
			if idleP95 <= 0 || duringP95 <= 0 {
				return
			}
			baselineMs := max(idleP95, cfg.MinIdleLatencyFloorMs)
			limitMs := baselineMs * cfg.MaxTrimAPILatencyMultiplier
			if duringP95 > limitMs {
				fail("trim", metric, fmt.Sprintf("during-trim p95 %.3fms exceeded %.1fx idle ceiling %.3fms (idle p95=%.3fms)",
					duringP95, cfg.MaxTrimAPILatencyMultiplier, limitMs, idleP95))
			}
		}
		checkAPIRatio("health_p95_ratio", tr.IdleHealthLatency.P95Ms, tr.DuringHealthLatency.P95Ms)
		checkAPIRatio("metadata_p95_ratio", tr.IdleMetaLatency.P95Ms, tr.DuringMetaLatency.P95Ms)
	}

	// Scenario D: Soak-lite.
	sk := report.Soak
	if sk.Operations > 0 {
		if sk.GoroutinesDelta > cfg.MaxSoakGoroutineGrowth {
			fail("soak", "goroutines", fmt.Sprintf("goroutine count grew by +%d (before=%d, after=%d, limit=+%d)",
				sk.GoroutinesDelta, sk.GoroutinesBefore, sk.GoroutinesAfter, cfg.MaxSoakGoroutineGrowth))
		}
		if sk.FDSource != "unsupported" && sk.FDsDelta > cfg.MaxSoakFDLeak {
			fail("soak", "fd_leak", fmt.Sprintf("open FD count grew by +%d via %s (before=%d, after=%d, limit=+%d)",
				sk.FDsDelta, sk.FDSource, sk.FDsBefore, sk.FDsAfter, cfg.MaxSoakFDLeak))
		}
		if sk.RSSBeforeBytes > 0 && sk.RSSAfterBytes > sk.RSSBeforeBytes {
			absDelta := sk.RSSAfterBytes - sk.RSSBeforeBytes
			if sk.RSSGrowthPercent > cfg.MaxSoakRSSGrowthPercent && absDelta > cfg.MinSoakRSSNoiseFloor {
				fail("soak", "rss_growth", fmt.Sprintf("post-GC RSS grew by +%.1f%% (%s -> %s, +%s; limit +%.1f%%)",
					sk.RSSGrowthPercent, formatBytes(sk.RSSBeforeBytes), formatBytes(sk.RSSAfterBytes),
					formatBytes(absDelta), cfg.MaxSoakRSSGrowthPercent))
			}
		}
	}

	// Baseline comparison (regress >20% p95 or >25% peak RSS = fail).
	if cfg.EnforceBaseline {
		if !baseline.HasPopulatedMetrics() {
			res.BaselineStatus = "uninitialized"
		} else {
			res.BaselineStatus = "compared"
			checkP95 := func(scenario string, actual float64, ref *float64) {
				if ref == nil || *ref <= 0 || actual <= 0 {
					return
				}
				limit := *ref * (1.0 + cfg.MaxP95RegressionRatio)
				if actual > limit {
					pct := ((actual - *ref) / *ref) * 100
					fail(scenario, "baseline_p95", fmt.Sprintf("p95 %.3fms regressed +%.1f%% vs baseline %.3fms (limit +%.0f%%)",
						actual, pct, *ref, cfg.MaxP95RegressionRatio*100))
				}
			}
			checkRSS := func(scenario string, actual uint64, ref *uint64) {
				if ref == nil || *ref == 0 || actual == 0 {
					return
				}
				limit := uint64(float64(*ref) * (1.0 + cfg.MaxRSSRegressionRatio))
				if actual > limit {
					pct := (float64(actual-*ref) / float64(*ref)) * 100
					fail(scenario, "baseline_rss", fmt.Sprintf("peak RSS %s regressed +%.1f%% vs baseline %s (limit +%.0f%%)",
						formatBytes(actual), pct, formatBytes(*ref), cfg.MaxRSSRegressionRatio*100))
				}
			}

			for _, p := range report.Probe {
				if ref, ok := baseline.Probe[p.Name]; ok {
					checkP95("probe:"+p.Name, p.Latency.P95Ms, ref.P95Ms)
					checkRSS("probe:"+p.Name, p.PeakRSSBytes, ref.PeakRSSBytes)
				}
			}
			for _, level := range report.ThumbnailBurst {
				key := fmt.Sprintf("c%d", level.Concurrency)
				if ref, ok := baseline.ThumbnailBurst[key]; ok {
					checkP95("thumbnail:"+key, level.ColdLatency.P95Ms, ref.P95Ms)
					checkRSS("thumbnail:"+key, level.PeakRSSBytes, ref.PeakRSSBytes)
				}
			}
			checkP95("trim", report.TrimConcurrent.TrimDurationMs, baseline.TrimConcurrent.P95Ms)
			checkRSS("trim", report.TrimConcurrent.PeakRSSBytes, baseline.TrimConcurrent.PeakRSSBytes)
			checkRSS("overall", report.PeakRSSBytes, baseline.OverallPeakRSS)
		}
	}

	return res
}

// RenderMarkdown renders a GitHub-Flavored Markdown summary suitable for
// $GITHUB_STEP_SUMMARY and uploaded CI artifacts.
func RenderMarkdown(r Report) string {
	var b strings.Builder

	status := "PASS"
	if !r.Gate.Passed {
		status = "FAIL"
	}

	fmt.Fprintf(&b, "## ARM64 Video Performance Summary (%s)\n\n", status)
	fmt.Fprintf(&b, "- **Host:** `%s/%s` (%d CPUs, RAM %s, Go soft limit %s)\n",
		r.Environment.GOOS, r.Environment.GOARCH, r.Environment.NumCPU,
		formatBytes(r.Environment.TotalRAMBytes), formatGoLimit(r.Environment.GoMemLimitBytes))
	fmt.Fprintf(&b, "- **Go:** `%s` | **Peak RSS:** %s | **Baseline:** `%s`\n\n",
		r.Environment.GoVersion, formatBytes(r.PeakRSSBytes), r.Gate.BaselineStatus)

	b.WriteString("### Scenario A: Probe / Metadata (>= 2 GiB Containers)\n\n")
	b.WriteString("| Container | Logical Size | Disk Alloc | P50 (ms) | P95 (ms) | P99 (ms) | Max Read | Header Bound | Peak RSS |\n")
	b.WriteString("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |\n")
	for _, p := range r.Probe {
		fmt.Fprintf(&b, "| `%s` | %s | %s | %.2f | %.2f | %.2f | %s | %s | %s |\n",
			p.Name, formatBytes(uint64(max(p.FileSizeBytes, 0))), formatBytes(uint64(max(p.AllocatedBytes, 0))),
			p.Latency.P50Ms, p.Latency.P95Ms, p.Latency.P99Ms,
			formatBytes(uint64(max(p.BytesReadMax, 0))), formatBytes(uint64(max(p.HeaderBoundBytes, 0))),
			formatBytes(p.PeakRSSBytes))
	}
	b.WriteString("\n")

	b.WriteString("### Scenario B: Thumbnail Burst (AV1 / VP8)\n\n")
	b.WriteString("| Concurrency | 200 | 503 | Sem Cap | Max Active | Cold P95 (ms) | Warm P95 (ms) | Speedup | Peak RSS |\n")
	b.WriteString("| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |\n")
	for _, l := range r.ThumbnailBurst {
		fmt.Fprintf(&b, "| %d | %d | %d | %d | %d | %.2f | %.2f | %.1fx | %s |\n",
			l.Concurrency, l.Status200, l.Status503, l.VideoSemCap, l.MaxObservedConcurrent,
			l.ColdLatency.P95Ms, l.WarmLatency.P95Ms, l.CacheSpeedupRatio, formatBytes(l.PeakRSSBytes))
	}
	b.WriteString("\n")

	tr := r.TrimConcurrent
	b.WriteString("### Scenario C: 10s Trim + Concurrent API + Cancellation\n\n")
	b.WriteString("| Metric | Value |\n")
	b.WriteString("| --- | --- |\n")
	fmt.Fprintf(&b, "| Trim wall time P95 | %.2f ms (%d trims, output %s each) |\n", tr.TrimDurationMs, tr.TrimRuns, formatBytes(uint64(max(tr.TrimOutputBytes, 0))))
	fmt.Fprintf(&b, "| Progress monotonic | `%t` (%d samples) |\n", tr.ProgressMonotonic, tr.ProgressSamples)
	fmt.Fprintf(&b, "| Health P95 (idle -> during trim) | %.2f ms -> %.2f ms (%.2fx, %d samples) |\n",
		tr.IdleHealthLatency.P95Ms, tr.DuringHealthLatency.P95Ms, tr.HealthP95Ratio, tr.DuringHealthLatency.Count)
	fmt.Fprintf(&b, "| Metadata P95 (idle -> during trim) | %.2f ms -> %.2f ms (%.2fx, %d samples) |\n",
		tr.IdleMetaLatency.P95Ms, tr.DuringMetaLatency.P95Ms, tr.MetaP95Ratio, tr.DuringMetaLatency.Count)
	fmt.Fprintf(&b, "| Metadata P50 (idle -> during trim) | %.2f ms -> %.2f ms |\n",
		tr.IdleMetaLatency.P50Ms, tr.DuringMetaLatency.P50Ms)
	fmt.Fprintf(&b, "| Cancellation | stopped=`%t` in %.2f ms, no leftover output=`%t` |\n",
		tr.CancelStoppedCleanly, tr.CancelDurationMs, tr.CancelLeftNoOutput)
	fmt.Fprintf(&b, "| Peak RSS | %s |\n\n", formatBytes(tr.PeakRSSBytes))

	sk := r.Soak
	b.WriteString("### Scenario D: Soak-Lite (100 Mixed Operations)\n\n")
	b.WriteString("| Metric | Before | After | Delta |\n")
	b.WriteString("| --- | ---: | ---: | ---: |\n")
	fmt.Fprintf(&b, "| Goroutines | %d | %d | %+d |\n", sk.GoroutinesBefore, sk.GoroutinesAfter, sk.GoroutinesDelta)
	fmt.Fprintf(&b, "| Post-GC RSS | %s | %s | %+.1f%% |\n",
		formatBytes(sk.RSSBeforeBytes), formatBytes(sk.RSSAfterBytes), sk.RSSGrowthPercent)
	fmt.Fprintf(&b, "| Open FDs (`%s`) | %d | %d | %+d |\n\n", sk.FDSource, sk.FDsBefore, sk.FDsAfter, sk.FDsDelta)

	if len(r.Gate.Violations) > 0 {
		b.WriteString("### Gate Violations\n\n")
		for _, v := range r.Gate.Violations {
			fmt.Fprintf(&b, "- **%s** (`%s`): %s\n", v.Scenario, v.Metric, v.Message)
		}
		b.WriteString("\n")
	}

	return b.String()
}

func formatGoLimit(limit int64) string {
	if limit <= 0 {
		return "unset"
	}
	return formatBytes(uint64(limit))
}

func formatBytes(n uint64) string {
	const (
		kib = 1024
		mib = 1024 * kib
		gib = 1024 * mib
	)
	switch {
	case n >= gib:
		return fmt.Sprintf("%.2f GiB", float64(n)/gib)
	case n >= mib:
		return fmt.Sprintf("%.2f MiB", float64(n)/mib)
	case n >= kib:
		return fmt.Sprintf("%.1f KiB", float64(n)/kib)
	default:
		return fmt.Sprintf("%d B", n)
	}
}
