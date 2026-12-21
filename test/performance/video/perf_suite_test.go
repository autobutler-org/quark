//go:build perfvideo

package videoperf

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image"
	_ "image/jpeg"
	"io"
	"maps"
	"math"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/auth"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/thumbnails"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/memutil"
	"github.com/autobutler-org/quark/pkg/util/ratelimitutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/shirou/gopsutil/v4/mem"
)

type perfHarness struct {
	t          *testing.T
	server     *httptest.Server
	client     *http.Client
	transport  *http.Transport
	token      string
	filesDir   string
	cacheDir   string
	countingFS *CountingVFS
	ioSem      *iosemutil.Semaphore
	eventBus   *eventbus.Bus
	jobQueue   *jobutil.Queue
	database   *db.DatabaseSqlc
}

func newPerfHarness(t *testing.T) *perfHarness {
	t.Helper()

	storage := testkit.NewSystemStorage(t)
	// Empty PATH guarantees zero external decoder/ffmpeg fallback (#2378).
	t.Setenv("PATH", t.TempDir())

	countingFS := NewCountingVFS(storage.Files)
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, countingFS); err != nil {
		t.Fatalf("register counting VFS: %v", err)
	}

	// Production's own pool, not dbtest.NewDB's: that one keeps a single idle
	// connection, so concurrent requests would each time a PostgreSQL
	// reconnect instead of the handler (#5212).
	database, err := db.ConnectToPostgres(dbtest.PostgresURL(t))
	if err != nil {
		t.Fatalf("connect to PostgreSQL: %v", err)
	}
	t.Cleanup(func() { database.Db.Close() })
	_, setup := testkit.CreateAdmin(t, database, "perf-admin", "perf-password", countingFS)

	eventBus := eventbus.New()
	ioSem := iosemutil.New()
	unlocks := visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	jobQueue := jobutil.NewQueue(jobutil.NewQueueParams{
		Database: database,
		EventBus: eventBus,
	})
	jobQueue.Register(jobutil.RegisterParams{
		Kind: videos.Kind,
		Handler: videos.NewHandler(videos.NewHandlerParams{
			Storage:  storage.Service,
			Registry: registry,
			Database: database,
			EventBus: eventBus,
		}),
	})
	jobQueue.Register(jobutil.RegisterParams{
		Kind: videos.TrimKind,
		Handler: videos.NewTrimHandler(videos.NewTrimHandlerParams{
			Storage:  storage.Service,
			Registry: registry,
			Database: database,
			EventBus: eventBus,
		}),
	})

	collector, err := system.Register()
	if err != nil {
		t.Fatalf("system.Register: %v", err)
	}

	policies := serverutil.NewRoutePolicies()
	authLimiter := ratelimitutil.New()
	loginGuard := ratelimitutil.NewLoginGuard(ratelimitutil.LoginGuardParams{})
	engine := testkit.NewAuthEngine(t, middleware.Config{
		Database:        database,
		AuthRateLimiter: authLimiter,
		LoginGuard:      loginGuard,
		Policies:        policies,
	},
		auth.NewRouter(auth.Deps{
			AuthRateLimiter: authLimiter,
			Database:        database,
			EventBus:        eventBus,
			LoginGuard:      loginGuard,
			Settings:        settingsutil.NewStore(database.Queries),
			Storage:         storage.Service,
			VFSRegistry:     registry,
		}),
		system.NewHealthRouter(system.HealthDeps{
			Collector: collector,
			Database:  database,
		}),
		system.NewJobsRouter(system.JobsDeps{
			Database: database,
			JobQueue: jobQueue,
			Storage:  storage.Service,
		}),
		videos.NewRouter(videos.Deps{
			Database:     database,
			EventBus:     eventBus,
			JobQueue:     jobQueue,
			PhotoUnlocks: unlocks,
			Storage:      storage.Service,
			VFSRegistry:  registry,
		}),
		thumbnails.NewRouter(thumbnails.Deps{
			Database:     database,
			IOSemaphore:  ioSem,
			PhotoUnlocks: unlocks,
			Storage:      storage.Service,
			VFSRegistry:  registry,
		}),
	)

	runCtx, cancel := context.WithCancel(context.Background())
	queueDone := make(chan struct{})
	go func() {
		defer close(queueDone)
		jobQueue.Run(runCtx)
	}()

	srv := httptest.NewServer(engine)
	transport := &http.Transport{
		MaxIdleConns:        64,
		MaxIdleConnsPerHost: 64,
		IdleConnTimeout:     30 * time.Second,
	}
	client := &http.Client{
		Transport: transport,
		Timeout:   60 * time.Second,
	}

	t.Cleanup(func() {
		client.CloseIdleConnections()
		srv.Close()
		cancel()
		<-queueDone
	})

	cacheDir, err := photos.CacheDir()
	if err != nil {
		t.Fatalf("photos.CacheDir: %v", err)
	}

	return &perfHarness{
		t:          t,
		server:     srv,
		client:     client,
		transport:  transport,
		token:      setup.SessionToken,
		filesDir:   storage.FilesPath,
		cacheDir:   cacheDir,
		countingFS: countingFS,
		ioSem:      ioSem,
		eventBus:   eventBus,
		jobQueue:   jobQueue,
		database:   database,
	}
}

func (h *perfHarness) do(method, target string, body any) (int, []byte, time.Duration, error) {
	var bodyReader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			return 0, nil, 0, err
		}
		bodyReader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, h.server.URL+target, bodyReader)
	if err != nil {
		return 0, nil, 0, err
	}
	req.Header.Set("Authorization", "Bearer "+h.token)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}

	start := time.Now()
	resp, err := h.client.Do(req)
	if err != nil {
		return 0, nil, time.Since(start), err
	}
	defer resp.Body.Close()
	data, readErr := io.ReadAll(resp.Body)
	elapsed := time.Since(start)
	if readErr != nil {
		return resp.StatusCode, nil, elapsed, readErr
	}
	return resp.StatusCode, data, elapsed, nil
}

func (h *perfHarness) clearThumbnailCache() {
	h.t.Helper()
	entries, err := os.ReadDir(h.cacheDir)
	if err != nil {
		h.t.Fatalf("read thumbnail cache dir %s: %v", h.cacheDir, err)
	}
	for _, e := range entries {
		if err := os.RemoveAll(filepath.Join(h.cacheDir, e.Name())); err != nil {
			h.t.Fatalf("remove cache entry %s: %v", e.Name(), err)
		}
	}
}

func (h *perfHarness) getMetadata(relPath string) (videos.VideoMetadataJSON, time.Duration, error) {
	status, body, elapsed, err := h.do(http.MethodGet, "/api/v0/videos/metadata?relPath="+url.QueryEscape(relPath), nil)
	if err != nil {
		return videos.VideoMetadataJSON{}, elapsed, err
	}
	if status != http.StatusOK {
		return videos.VideoMetadataJSON{}, elapsed, fmt.Errorf("GET metadata %s = %d: %s", relPath, status, string(body))
	}
	var out videos.VideoMetadataJSON
	if err := json.Unmarshal(body, &out); err != nil {
		return videos.VideoMetadataJSON{}, elapsed, fmt.Errorf("decode metadata %s: %w", relPath, err)
	}
	return out, elapsed, nil
}

func (h *perfHarness) getHealth() (time.Duration, error) {
	status, body, elapsed, err := h.do(http.MethodGet, "/api/v0/health", nil)
	if err != nil {
		return elapsed, err
	}
	if status != http.StatusOK {
		return elapsed, fmt.Errorf("GET health = %d: %s", status, string(body))
	}
	return elapsed, nil
}

func (h *perfHarness) enqueueTrim(relPath string, startMs, endMs int64) (int64, error) {
	status, body, _, err := h.do(http.MethodPost, "/api/v0/videos/trim", map[string]any{
		"relPath": relPath,
		"startMs": startMs,
		"endMs":   endMs,
	})
	if err != nil {
		return 0, err
	}
	if status != http.StatusAccepted {
		return 0, fmt.Errorf("POST /videos/trim = %d: %s", status, string(body))
	}
	var resp struct {
		JobID int64 `json:"jobId"`
	}
	if err := json.Unmarshal(body, &resp); err != nil || resp.JobID == 0 {
		return 0, fmt.Errorf("decode trim response %q: %v", string(body), err)
	}
	return resp.JobID, nil
}

func (h *perfHarness) getJob(id int64) (jobutil.Job, error) {
	status, body, _, err := h.do(http.MethodGet, fmt.Sprintf("/api/v0/jobs/%d", id), nil)
	if err != nil {
		return jobutil.Job{}, err
	}
	if status != http.StatusOK {
		return jobutil.Job{}, fmt.Errorf("GET /jobs/%d = %d: %s", id, status, string(body))
	}
	var job jobutil.Job
	if err := json.Unmarshal(body, &job); err != nil {
		return jobutil.Job{}, err
	}
	return job, nil
}

func (h *perfHarness) hostPath(relPath string) string {
	return filepath.Join(h.filesDir, filepath.FromSlash(relPath))
}

// runTrim queues a trim, polls it to completion, passing every progress it
// reads to onPoll, and returns the clip's path.
func (h *perfHarness) runTrim(relPath string, startMs, endMs int64, onPoll func(progress float64)) (string, error) {
	jobID, err := h.enqueueTrim(relPath, startMs, endMs)
	if err != nil {
		return "", err
	}
	deadline := time.Now().Add(60 * time.Second)
	for time.Now().Before(deadline) {
		job, err := h.getJob(jobID)
		if err != nil {
			return "", err
		}
		onPoll(job.Progress)
		switch job.Status {
		case jobutil.StatusCompleted:
			var detail videos.TrimJobDetail
			if err := json.Unmarshal(job.Detail, &detail); err != nil || detail.RelPath == "" {
				return "", fmt.Errorf("trim job %d detail %q missing output relPath: %v", jobID, string(job.Detail), err)
			}
			return detail.RelPath, nil
		case jobutil.StatusPending, jobutil.StatusRunning:
			time.Sleep(5 * time.Millisecond)
		default:
			return "", fmt.Errorf("trim job %d failed with status %s: %s", jobID, job.Status, job.Error)
		}
	}
	return "", fmt.Errorf("trim job %d timed out", jobID)
}

func TestVideoPerformanceSuite(t *testing.T) {
	h := newPerfHarness(t)

	// Apply Quark's production 60% RAM soft memory limit and restore after test.
	prevLimit := debug.SetMemoryLimit(-1)
	t.Cleanup(func() {
		debug.SetMemoryLimit(prevLimit)
	})
	limitRes, err := memutil.ApplyGoLimit(memutil.ApplyGoLimitParams{})
	if err != nil {
		t.Logf("warning: ApplyGoLimit failed: %v", err)
	}
	activeGoLimit := limitRes.Limit
	totalRAM := limitRes.TotalRAM
	if limitRes.FromEnv || activeGoLimit <= 0 {
		cur := debug.SetMemoryLimit(-1)
		if cur < math.MaxInt64 {
			activeGoLimit = cur
		}
	}
	if totalRAM == 0 {
		if vm, vmErr := mem.VirtualMemory(); vmErr == nil {
			totalRAM = vm.Total
		}
	}

	overallRSS := StartRSSMonitor(10 * time.Millisecond)

	perfDir := filepath.Join(h.filesDir, "perf")
	thumbsDir := filepath.Join(perfDir, "thumbs")
	if err := os.MkdirAll(thumbsDir, 0o755); err != nil {
		t.Fatalf("create perf fixture dirs: %v", err)
	}

	// Build >= 2 GiB sparse containers (only a few MiB of physical disk blocks).
	mp4Corpus := corpusPath(t, "h264-gop12.mp4")
	tsCorpus := corpusPath(t, "h264-aac.ts")

	faststartInfo, err := BuildSparseMP4(filepath.Join(perfDir, "large_faststart.mp4"), mp4Corpus, SparseMP4Options{
		LogicalSize: DefaultLargeFileSize,
		Duration:    DefaultLargeDuration,
		MoovAtEnd:   false,
	})
	if err != nil {
		t.Fatalf("BuildSparseMP4 faststart: %v", err)
	}
	moovEndInfo, err := BuildSparseMP4(filepath.Join(perfDir, "large_moov_end.mp4"), mp4Corpus, SparseMP4Options{
		LogicalSize: DefaultLargeFileSize,
		Duration:    DefaultLargeDuration,
		MoovAtEnd:   true,
	})
	if err != nil {
		t.Fatalf("BuildSparseMP4 moov-at-end: %v", err)
	}
	tsInfo, err := BuildSparseMPEGTS(filepath.Join(perfDir, "large_stream.ts"), tsCorpus, DefaultLargeFileSize)
	if err != nil {
		t.Fatalf("BuildSparseMPEGTS: %v", err)
	}

	// Copy AV1 and VP8 corpus files into 8 distinct paths for concurrent thumbnail bursts.
	av1Bytes, err := os.ReadFile(corpusPath(t, "av1-opus.webm"))
	if err != nil {
		t.Fatalf("read av1 fixture: %v", err)
	}
	vp8Bytes, err := os.ReadFile(corpusPath(t, "vp8-vorbis.webm"))
	if err != nil {
		t.Fatalf("read vp8 fixture: %v", err)
	}
	thumbRelPaths := make([]string, 8)
	// Backdate fixture modification times so thumbnail cache entries written later
	// always satisfy cachedInfo.ModTime().After(srcInfo.ModTime), even on Linux
	// filesystems with coarse timestamp granularity.
	fixtureMtime := time.Now().Add(-10 * time.Second)
	for i := range 8 {
		name := fmt.Sprintf("av1_%d.webm", i)
		payload := av1Bytes
		if i%2 == 1 {
			name = fmt.Sprintf("vp8_%d.webm", i)
			payload = vp8Bytes
		}
		dst := filepath.Join(thumbsDir, name)
		if err := os.WriteFile(dst, payload, 0o644); err != nil {
			t.Fatalf("write thumbnail fixture %s: %v", name, err)
		}
		if err := os.Chtimes(dst, fixtureMtime, fixtureMtime); err != nil {
			t.Fatalf("chtimes thumbnail fixture %s: %v", name, err)
		}
		thumbRelPaths[i] = "perf/thumbs/" + name
	}

	report := Report{
		SchemaVersion: 1,
		Environment: Environment{
			Timestamp:       time.Now().UTC().Format(time.RFC3339),
			CommitSHA:       os.Getenv("GITHUB_SHA"),
			GoVersion:       runtime.Version(),
			GOOS:            runtime.GOOS,
			GOARCH:          runtime.GOARCH,
			NumCPU:          runtime.NumCPU(),
			TotalRAMBytes:   totalRAM,
			GoMemLimitBytes: activeGoLimit,
		},
	}

	// Scenario A: Probe / metadata on >= 2 GiB MP4 (faststart + moov-at-end) and TS.
	t.Run("ScenarioA_ProbeLargeContainers", func(t *testing.T) {
		report.Probe = runScenarioAProbe(t, h, []probeSpec{
			{name: "mp4_faststart_2gib", relPath: "perf/large_faststart.mp4", info: faststartInfo, headerBound: 1 << 20},
			{name: "mp4_moov_end_2gib", relPath: "perf/large_moov_end.mp4", info: moovEndInfo, headerBound: 1 << 20},
			{name: "mpegts_2gib", relPath: "perf/large_stream.ts", info: tsInfo, headerBound: (8 << 20) + (256 << 10)},
		})
	})

	// Scenario B: Thumbnail burst (1 / 2 / 4 / 8 concurrent AV1 & VP8 GETs, cold vs warm cache).
	t.Run("ScenarioB_ThumbnailBurst", func(t *testing.T) {
		report.ThumbnailBurst = runScenarioBThumbnailBurst(t, h, thumbRelPaths)
	})

	// Scenario C: 10s trim job on >= 2 GiB file + concurrent health/metadata + cancellation.
	t.Run("ScenarioC_TrimConcurrentAndCancel", func(t *testing.T) {
		report.TrimConcurrent = runScenarioCTrim(t, h, "perf/large_faststart.mp4", faststartInfo.LogicalSize)
	})

	// Scenario D: Soak-lite (100 mixed metadata/thumbnail/trim ops).
	t.Run("ScenarioD_SoakLite", func(t *testing.T) {
		soakTrimPath := filepath.Join(perfDir, "soak_trim_source.mp4")
		if _, err := BuildSparseMP4(soakTrimPath, mp4Corpus, SparseMP4Options{
			LogicalSize:      DefaultLargeFileSize,
			Duration:         DefaultLargeDuration,
			VideoSampleBytes: 4096,
		}); err != nil {
			t.Fatalf("BuildSparseMP4 soak source: %v", err)
		}
		report.Soak = runScenarioDSoak(t, h, []string{
			"perf/large_faststart.mp4",
			"perf/large_moov_end.mp4",
			"perf/large_stream.ts",
		}, thumbRelPaths, "perf/soak_trim_source.mp4")
	})

	report.PeakRSSBytes = overallRSS.Stop()

	baselinePath := os.Getenv("VIDEO_PERF_BASELINE_PATH")
	if baselinePath == "" {
		baselinePath = "baseline_arm64.json"
	}
	baseline, err := LoadBaseline(baselinePath)
	if err != nil {
		t.Fatalf("LoadBaseline(%s): %v", baselinePath, err)
	}

	enforceBaseline := os.Getenv("VIDEO_PERF_BASELINE_ENFORCE") != "0"
	report.Gate = EvaluateGate(report, baseline, DefaultGateConfig(enforceBaseline))

	outputDir := os.Getenv("VIDEO_PERF_OUTPUT_DIR")
	if outputDir == "" {
		outputDir = filepath.Join("..", "..", "..", "test-results", "performance", "video")
	}
	if err := os.MkdirAll(outputDir, 0o755); err != nil {
		t.Fatalf("create output dir %s: %v", outputDir, err)
	}

	jsonBytes, err := json.MarshalIndent(report, "", "  ")
	if err != nil {
		t.Fatalf("marshal report JSON: %v", err)
	}
	jsonPath := filepath.Join(outputDir, "results.json")
	if err := os.WriteFile(jsonPath, append(jsonBytes, '\n'), 0o644); err != nil {
		t.Fatalf("write %s: %v", jsonPath, err)
	}

	md := RenderMarkdown(report)
	mdPath := filepath.Join(outputDir, "summary.md")
	if err := os.WriteFile(mdPath, []byte(md), 0o644); err != nil {
		t.Fatalf("write %s: %v", mdPath, err)
	}
	t.Log("\n" + md)

	if !report.Gate.Passed {
		var msgs []string
		for _, v := range report.Gate.Violations {
			msgs = append(msgs, fmt.Sprintf("[%s/%s] %s", v.Scenario, v.Metric, v.Message))
		}
		t.Fatalf("video performance gate failed (%d violations):\n- %s", len(msgs), strings.Join(msgs, "\n- "))
	}
}

type probeSpec struct {
	name        string
	relPath     string
	info        SparseFixtureInfo
	headerBound int64
}

func runScenarioAProbe(t *testing.T, h *perfHarness, specs []probeSpec) []ProbeCaseResult {
	t.Helper()
	iters := envInt("VIDEO_PERF_PROBE_ITERS", 10)
	results := make([]ProbeCaseResult, 0, len(specs))

	for _, spec := range specs {
		rssMon := StartRSSMonitor(5 * time.Millisecond)

		// Warmup request outside measured samples.
		meta, _, err := h.getMetadata(spec.relPath)
		if err != nil {
			rssMon.Stop()
			t.Fatalf("warmup probe %s: %v", spec.name, err)
		}
		if meta.FileSize < (2<<30) || meta.VideoCodec != "h264" {
			rssMon.Stop()
			t.Fatalf("unexpected probe metadata for %s: %+v", spec.name, meta)
		}

		latencies := make([]time.Duration, 0, iters)
		var maxBytesRead int64
		for range iters {
			h.countingFS.ResetPath(spec.relPath)
			_, elapsed, err := h.getMetadata(spec.relPath)
			if err != nil {
				rssMon.Stop()
				t.Fatalf("probe %s: %v", spec.name, err)
			}
			latencies = append(latencies, elapsed)
			if readBytes := h.countingFS.BytesRead(spec.relPath); readBytes > maxBytesRead {
				maxBytesRead = readBytes
			}
		}

		results = append(results, ProbeCaseResult{
			Name:             spec.name,
			FileSizeBytes:    spec.info.LogicalSize,
			AllocatedBytes:   spec.info.AllocatedBytes,
			Latency:          SummarizeLatencies(latencies),
			BytesReadMax:     maxBytesRead,
			HeaderBoundBytes: spec.headerBound,
			PeakRSSBytes:     rssMon.Stop(),
		})
	}
	return results
}

func runScenarioBThumbnailBurst(t *testing.T, h *perfHarness, relPaths []string) []ThumbnailLevelResult {
	t.Helper()
	levels := []int{1, 2, 4, 8}
	videoSem := h.ioSem.For(iosemutil.Video)
	semCap := videoSem.Cap()
	wantCap := max(1, runtime.NumCPU()/2)
	if semCap != wantCap {
		t.Fatalf("iosemutil.Video cap = %d, want %d for %d CPUs", semCap, wantCap, runtime.NumCPU())
	}

	results := make([]ThumbnailLevelResult, 0, len(levels))

	for _, conc := range levels {
		// Enough requests at each level that p95 is not simply the slowest one.
		// Cold requests decode, so there are fewer of them.
		coldRounds := max(3, 24/conc)
		warmRounds := 200 / conc

		rssMon := StartRSSMonitor(5 * time.Millisecond)

		var maxActive atomic.Int64
		stopSample := make(chan struct{})
		sampleDone := make(chan struct{})
		go func() {
			defer close(sampleDone)
			ticker := time.NewTicker(time.Millisecond)
			defer ticker.Stop()
			for {
				active := int64(semCap - videoSem.Available())
				for {
					cur := maxActive.Load()
					if active <= cur || maxActive.CompareAndSwap(cur, active) {
						break
					}
				}
				select {
				case <-ticker.C:
				case <-stopSample:
					return
				}
			}
		}()

		var (
			coldLatencies []time.Duration
			status200     int
			status503     int
			otherErrors   int
		)

		for range coldRounds {
			h.clearThumbnailCache()
			batchLat, s200, s503, errs := runThumbnailBatch(h, relPaths[:conc])
			coldLatencies = append(coldLatencies, batchLat...)
			status200 += s200
			status503 += s503
			otherErrors += errs
		}

		close(stopSample)
		<-sampleDone

		// The cache is now hot for relPaths[:conc]. Hold every video slot while
		// reading it: a cache hit never takes one, so all of these are served.
		for range semCap {
			if !videoSem.Acquire(context.Background(), time.Second) {
				t.Fatal("video semaphore still held after the cold burst")
			}
		}
		var (
			warmLatencies []time.Duration
			warmBlocked   int
		)
		for range warmRounds {
			batchLat, s200, _, _ := runThumbnailBatch(h, relPaths[:conc])
			warmLatencies = append(warmLatencies, batchLat...)
			if warmBlocked = conc - s200; warmBlocked > 0 {
				break // each blocked request waits out the semaphore's 30 s timeout
			}
		}
		for range semCap {
			videoSem.Release()
		}

		coldP95Dur := Percentile(coldLatencies, 95)
		warmP95Dur := Percentile(warmLatencies, 95)
		speedup := 0.0
		if warmP95Dur > 0 {
			speedup = round3(float64(coldP95Dur) / float64(warmP95Dur))
		} else if coldP95Dur > 0 {
			speedup = 1000.0
		}

		results = append(results, ThumbnailLevelResult{
			Concurrency:           conc,
			Requests:              conc * coldRounds,
			Status200:             status200,
			Status503:             status503,
			OtherErrors:           otherErrors,
			VideoSemCap:           semCap,
			MaxObservedConcurrent: int(maxActive.Load()),
			ColdLatency:           SummarizeLatencies(coldLatencies),
			WarmLatency:           SummarizeLatencies(warmLatencies),
			CacheSpeedupRatio:     speedup,
			WarmBlocked:           warmBlocked,
			PeakRSSBytes:          rssMon.Stop(),
		})
	}
	return results
}

func runThumbnailBatch(h *perfHarness, relPaths []string) (latencies []time.Duration, s200, s503, otherErr int) {
	type outcome struct {
		elapsed time.Duration
		status  int
		valid   bool
	}
	outcomes := make([]outcome, len(relPaths))
	var wg sync.WaitGroup
	startGate := make(chan struct{})

	for i, rel := range relPaths {
		wg.Add(1)
		go func(idx int, p string) {
			defer wg.Done()
			<-startGate
			code, body, elapsed, err := h.do(http.MethodGet, "/api/v0/thumbnails/"+p+"?size=lg", nil)
			if err != nil {
				outcomes[idx] = outcome{elapsed: elapsed, status: 0, valid: false}
				return
			}
			valid := false
			if code == http.StatusOK {
				_, format, decErr := image.DecodeConfig(bytes.NewReader(body))
				valid = decErr == nil && format == "jpeg"
			}
			outcomes[idx] = outcome{elapsed: elapsed, status: code, valid: valid}
		}(i, rel)
	}
	close(startGate)
	wg.Wait()

	latencies = make([]time.Duration, 0, len(outcomes))
	for _, o := range outcomes {
		latencies = append(latencies, o.elapsed)
		switch {
		case o.status == http.StatusOK && o.valid:
			s200++
		case o.status == http.StatusServiceUnavailable:
			s503++
		default:
			otherErr++
		}
	}
	return latencies, s200, s503, otherErr
}

// trimAPISamples is how many health and metadata requests each phase of
// Scenario C times at least, so that p95 is backed by ten slower requests.
const trimAPISamples = 200

// apiLoad requests /health and /videos/metadata, each in a loop of its own,
// until stop is called. Both phases of Scenario C are timed under it, so they
// differ only in whether a trim is running.
type apiLoad struct {
	mu     sync.Mutex
	health []time.Duration
	meta   []time.Duration
	errs   atomic.Int64
	done   chan struct{}
	wg     sync.WaitGroup
}

func startAPILoad(h *perfHarness, relPath string) *apiLoad {
	l := &apiLoad{done: make(chan struct{})}
	loop := func(samples *[]time.Duration, request func() (time.Duration, error)) {
		defer l.wg.Done()
		for {
			select {
			case <-l.done:
				return
			default:
			}
			d, err := request()
			if err != nil {
				l.errs.Add(1)
				continue
			}
			l.mu.Lock()
			*samples = append(*samples, d)
			l.mu.Unlock()
		}
	}
	l.wg.Add(2)
	go loop(&l.health, h.getHealth)
	go loop(&l.meta, func() (time.Duration, error) {
		_, d, err := h.getMetadata(relPath)
		return d, err
	})
	return l
}

// sampled reports whether both endpoints have trimAPISamples latencies.
func (l *apiLoad) sampled() bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	return min(len(l.health), len(l.meta)) >= trimAPISamples
}

func (l *apiLoad) stop() {
	close(l.done)
	l.wg.Wait()
}

func runScenarioCTrim(t *testing.T, h *perfHarness, sourceRel string, sourceSize int64) TrimConcurrentResult {
	t.Helper()
	rssMon := StartRSSMonitor(5 * time.Millisecond)
	defer rssMon.Stop()

	// Warm /health once so Collector's 5s host sample is cached before idle measurement.
	if _, err := h.getHealth(); err != nil {
		t.Fatalf("warmup health: %v", err)
	}
	if _, _, err := h.getMetadata(sourceRel); err != nil {
		t.Fatalf("warmup metadata: %v", err)
	}

	deadline := time.Now().Add(2 * time.Minute)
	idle := startAPILoad(h, sourceRel)
	for !idle.sampled() && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	idle.stop()

	// Subscribe to EventBus to capture all progress events for the trim jobs.
	// Track event-stream progress and polled-API progress separately so
	// asynchronous EventBus delivery never interleaves out of order with polls.
	events, unsub := h.eventBus.Subscribe("video-perf-trim")
	defer unsub()
	eventProgress := map[int64][]float64{}
	evStop := make(chan struct{})
	evDone := make(chan struct{})
	go func() {
		defer close(evDone)
		for {
			select {
			case e, ok := <-events:
				if !ok {
					return
				}
				if job, ok := e.Data.(jobutil.Job); ok {
					eventProgress[job.ID] = append(eventProgress[job.ID], job.Progress)
				}
			case <-evStop:
				return
			}
		}
	}()

	// One 10s trim takes about 100 ms, too short to sample a p95 in, so run
	// them back to back until both endpoints have their samples.
	var (
		trimTimes    []time.Duration
		pollProgress [][]float64
		outputBytes  int64
	)
	during := startAPILoad(h, sourceRel)
	for !during.sampled() && time.Now().Before(deadline) {
		trimStart := time.Now()
		var polls []float64
		clipRel, err := h.runTrim(sourceRel, 60_000, 70_000, func(p float64) { polls = append(polls, p) })
		if err != nil {
			during.stop()
			t.Fatalf("10s trim: %v", err)
		}
		trimTimes = append(trimTimes, time.Since(trimStart))
		pollProgress = append(pollProgress, polls)
		if len(trimTimes) == 1 {
			outputBytes = checkTrimmedClip(t, h, clipRel)
		}
		// Clean up trimmed output immediately to keep disk footprint tiny.
		_ = os.Remove(h.hostPath(clipRel))
	}
	during.stop()
	close(evStop)
	<-evDone

	if !idle.sampled() || !during.sampled() {
		t.Fatalf("fewer than %d samples of each endpoint before the deadline", trimAPISamples)
	}
	if errs := idle.errs.Load() + during.errs.Load(); errs > 0 {
		t.Errorf("observed %d API errors around the concurrent trims", errs)
	}

	// Verify both EventBus and polled progress streams are monotonic in [0, 1].
	isMonotonic := func(seq []float64) bool {
		for i, p := range seq {
			if p < 0 || p > 1 {
				return false
			}
			if i > 0 && p+1e-9 < seq[i-1] {
				return false
			}
		}
		return true
	}
	totalSamples, monotonic := 0, true
	for _, seq := range slices.Concat(pollProgress, slices.Collect(maps.Values(eventProgress))) {
		totalSamples += len(seq)
		monotonic = monotonic && isMonotonic(seq)
	}
	monotonic = monotonic && totalSamples > 0

	// Verify in-flight cancellation stops work cleanly and leaves no output file.
	cancelStopped, cancelDur, cancelNoOutput := verifyTrimCancellation(t, h, sourceRel)

	idleHealthSum := SummarizeLatencies(idle.health)
	idleMetaSum := SummarizeLatencies(idle.meta)
	duringHealthSum := SummarizeLatencies(during.health)
	duringMetaSum := SummarizeLatencies(during.meta)

	ratio := func(idle, during float64) float64 {
		if idle <= 0 {
			return 0
		}
		return round3(during / idle)
	}

	return TrimConcurrentResult{
		SourceSizeBytes:      sourceSize,
		TrimRuns:             len(trimTimes),
		TrimDurationMs:       round3(durationMs(Percentile(trimTimes, 95))),
		TrimOutputBytes:      outputBytes,
		ProgressSamples:      totalSamples,
		ProgressMonotonic:    monotonic,
		IdleHealthLatency:    idleHealthSum,
		IdleMetaLatency:      idleMetaSum,
		DuringHealthLatency:  duringHealthSum,
		DuringMetaLatency:    duringMetaSum,
		HealthP95Ratio:       ratio(idleHealthSum.P95Ms, duringHealthSum.P95Ms),
		MetaP95Ratio:         ratio(idleMetaSum.P95Ms, duringMetaSum.P95Ms),
		CancelStoppedCleanly: cancelStopped,
		CancelDurationMs:     round3(durationMs(cancelDur)),
		CancelLeftNoOutput:   cancelNoOutput,
		PeakRSSBytes:         rssMon.Peak(),
	}
}

// checkTrimmedClip checks that the clip a 10s trim made plays for about that
// long, and returns its size.
func checkTrimmedClip(t *testing.T, h *perfHarness, clipRel string) int64 {
	t.Helper()
	stat, err := os.Stat(h.hostPath(clipRel))
	if err != nil {
		t.Fatalf("stat trimmed output: %v", err)
	}
	meta, _, err := h.getMetadata(clipRel)
	if err != nil {
		t.Fatalf("probe trimmed output %s: %v", clipRel, err)
	}
	if math.Abs(meta.Duration-10.0) > 1.0 {
		t.Errorf("trimmed output duration = %.3fs, want ~10s", meta.Duration)
	}
	return stat.Size()
}

func verifyTrimCancellation(t *testing.T, h *perfHarness, sourceRel string) (stopped bool, elapsed time.Duration, noOutput bool) {
	t.Helper()
	perfDir := filepath.Join(h.filesDir, "perf")
	beforeEntries, err := os.ReadDir(perfDir)
	if err != nil {
		t.Fatalf("read perf dir before cancel: %v", err)
	}
	beforeNames := make(map[string]bool, len(beforeEntries))
	for _, e := range beforeEntries {
		beforeNames[e.Name()] = true
	}

	// Slow source reads slightly so the 60s trim is guaranteed to be running
	// when DELETE /api/v0/jobs/{id} arrives.
	h.countingFS.SetReadDelay(sourceRel, 4*time.Millisecond)
	defer h.countingFS.SetReadDelay(sourceRel, 0)

	jobID, err := h.enqueueTrim(sourceRel, 120_000, 180_000)
	if err != nil {
		t.Fatalf("enqueue cancelable trim: %v", err)
	}

	// Wait for the worker to claim the job and start copying.
	startWait := time.Now().Add(10 * time.Second)
	for time.Now().Before(startWait) {
		job, err := h.getJob(jobID)
		if err != nil {
			t.Fatalf("poll cancelable job %d: %v", jobID, err)
		}
		if job.Status == jobutil.StatusRunning {
			break
		}
		if job.Status != jobutil.StatusPending {
			break
		}
		time.Sleep(5 * time.Millisecond)
	}

	cancelStart := time.Now()
	status, body, _, err := h.do(http.MethodDelete, fmt.Sprintf("/api/v0/jobs/%d", jobID), nil)
	if err != nil {
		t.Fatalf("DELETE /jobs/%d: %v", jobID, err)
	}
	if status != http.StatusOK {
		t.Fatalf("DELETE /jobs/%d = %d: %s", jobID, status, string(body))
	}

	// Confirm the job settles as canceled promptly.
	settleDeadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(settleDeadline) {
		job, err := h.getJob(jobID)
		if err != nil {
			t.Fatalf("poll canceled job %d: %v", jobID, err)
		}
		if job.Status == jobutil.StatusCanceled {
			stopped = true
			elapsed = time.Since(cancelStart)
			break
		}
		time.Sleep(5 * time.Millisecond)
	}

	// The job reads as canceled before its handler has returned, and until then
	// the write's temporary file sits beside the source. Wait for it to go: a
	// file the trim really left behind outlasts the deadline.
	leftovers := func() []string {
		entries, err := os.ReadDir(perfDir)
		if err != nil {
			t.Fatalf("read perf dir after cancel: %v", err)
		}
		var names []string
		for _, e := range entries {
			if !beforeNames[e.Name()] {
				names = append(names, e.Name())
			}
		}
		return names
	}
	time.Sleep(50 * time.Millisecond)
	left := leftovers()
	for cleanupDeadline := time.Now().Add(5 * time.Second); len(left) > 0 && time.Now().Before(cleanupDeadline); left = leftovers() {
		time.Sleep(20 * time.Millisecond)
	}
	for _, name := range left {
		t.Logf("canceled trim left %s behind", name)
		_ = os.Remove(filepath.Join(perfDir, name))
	}
	noOutput = len(left) == 0
	return stopped, elapsed, noOutput
}

func runScenarioDSoak(t *testing.T, h *perfHarness, probeRels, thumbRels []string, trimSourceRel string) SoakResult {
	t.Helper()

	// Warmup before snapshotting baseline so connection pools and caches are settled.
	if _, _, err := h.getMetadata(probeRels[0]); err != nil {
		t.Fatalf("soak warmup metadata: %v", err)
	}
	if code, _, _, err := h.do(http.MethodGet, "/api/v0/thumbnails/"+thumbRels[0]+"?size=lg", nil); err != nil || code != http.StatusOK {
		t.Fatalf("soak warmup thumbnail: code=%d err=%v", code, err)
	}
	if err := runSingleTrimAndCleanup(h, trimSourceRel, 10_000, 12_000); err != nil {
		t.Fatalf("soak warmup trim: %v", err)
	}

	settle := func() (goroutines int, rss uint64, fds int, fdSource string) {
		h.client.CloseIdleConnections()
		runtime.GC()
		debug.FreeOSMemory()
		time.Sleep(150 * time.Millisecond)
		runtime.GC()
		goroutines = runtime.NumGoroutine()
		var err error
		rss, err = CurrentRSSBytes()
		if err != nil {
			t.Fatalf("CurrentRSSBytes: %v", err)
		}
		fds, fdSource, err = OpenFDCount()
		if err != nil {
			t.Fatalf("OpenFDCount: %v", err)
		}
		return goroutines, rss, fds, fdSource
	}

	gBefore, rssBefore, fdBefore, fdSource := settle()
	rssMon := StartRSSMonitor(10 * time.Millisecond)

	const totalOps = 100
	var metaOps, thumbOps, trimOps int

	for i := range totalOps {
		switch i % 10 {
		case 9:
			// 10 short trims across the 100-op soak.
			startMs := int64((i + 1) * 5_000)
			if err := runSingleTrimAndCleanup(h, trimSourceRel, startMs, startMs+2_000); err != nil {
				rssMon.Stop()
				t.Fatalf("soak op %d (trim): %v", i, err)
			}
			trimOps++
		case 2, 5, 8:
			// 30 thumbnail requests (mix of cold and warm cache).
			if thumbOps%6 == 0 {
				h.clearThumbnailCache()
			}
			rel := thumbRels[thumbOps%len(thumbRels)]
			code, _, _, err := h.do(http.MethodGet, "/api/v0/thumbnails/"+rel+"?size=lg", nil)
			if err != nil || code != http.StatusOK {
				rssMon.Stop()
				t.Fatalf("soak op %d (thumbnail %s): code=%d err=%v", i, rel, code, err)
			}
			thumbOps++
		default:
			// 60 metadata probes cycling across all >= 2 GiB containers.
			rel := probeRels[metaOps%len(probeRels)]
			if _, _, err := h.getMetadata(rel); err != nil {
				rssMon.Stop()
				t.Fatalf("soak op %d (metadata %s): %v", i, rel, err)
			}
			metaOps++
		}
	}

	peakRSS := rssMon.Stop()
	gAfter, rssAfter, fdAfter, _ := settle()

	growthPct := 0.0
	if rssBefore > 0 {
		growthPct = round3(((float64(rssAfter) - float64(rssBefore)) / float64(rssBefore)) * 100.0)
	}

	return SoakResult{
		Operations:       metaOps + thumbOps + trimOps,
		MetadataOps:      metaOps,
		ThumbnailOps:     thumbOps,
		TrimOps:          trimOps,
		GoroutinesBefore: gBefore,
		GoroutinesAfter:  gAfter,
		GoroutinesDelta:  gAfter - gBefore,
		RSSBeforeBytes:   rssBefore,
		RSSAfterBytes:    rssAfter,
		RSSGrowthPercent: growthPct,
		FDsBefore:        fdBefore,
		FDsAfter:         fdAfter,
		FDsDelta:         fdAfter - fdBefore,
		FDSource:         fdSource,
		PeakRSSBytes:     peakRSS,
	}
}

func runSingleTrimAndCleanup(h *perfHarness, relPath string, startMs, endMs int64) error {
	clipRel, err := h.runTrim(relPath, startMs, endMs, func(float64) {})
	if err != nil {
		return err
	}
	return os.Remove(h.hostPath(clipRel))
}

func envInt(key string, fallback int) int {
	raw := strings.TrimSpace(os.Getenv(key))
	if raw == "" {
		return fallback
	}
	v, err := strconv.Atoi(raw)
	if err != nil || v <= 0 {
		return fallback
	}
	return v
}
