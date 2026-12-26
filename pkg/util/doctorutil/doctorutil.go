// Package doctorutil probes optional host software and platform capabilities,
// derives per-feature availability, caches reports for HTTP polling, and renders
// plain-text diagnostics for the CLI.
package doctorutil

import (
	"context"
	"fmt"
	"slices"
	"sync"
	"time"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
)

// DefaultProbeTimeout bounds each individual probe so a hung host check
// degrades only that check rather than wedging the whole report.
const DefaultProbeTimeout = 2 * time.Second

// Status describes the health of a single check or derived feature.
// There is intentionally no "unknown" status: broken or unreachable
// dependencies fold into unavailable (or degraded when partially working)
// with the reason in Detail.
type Status string

const (
	StatusOK          Status = "ok"
	StatusDegraded    Status = "degraded"
	StatusUnavailable Status = "unavailable"
)

// CheckKind categorizes what kind of host dependency a Check probes.
type CheckKind string

const (
	CheckKindBinary   CheckKind = "binary"
	CheckKindPlatform CheckKind = "platform"
	CheckKindProbe    CheckKind = "probe"
	CheckKindConfig   CheckKind = "config"
)

// Fix describes how the operator can resolve a degraded or unavailable check.
type Fix struct {
	Summary string `json:"summary"`
	Command string `json:"command,omitempty"`
	URL     string `json:"url,omitempty"`
}

// Check is the outcome of probing one optional dependency or host capability.
type Check struct {
	ID     string    `json:"id"`
	Name   string    `json:"name"`
	Kind   CheckKind `json:"kind" enum:"binary,platform,probe,config"`
	Status Status    `json:"status" enum:"ok,degraded,unavailable"`
	Detail string    `json:"detail"`
	Fix    *Fix      `json:"fix,omitempty"`
}

// Feature represents a user-facing capability whose status is derived from the
// worst status of its referenced checks. A feature with zero checks is always
// ok (native implementation with no external dependencies).
type Feature struct {
	ID          string   `json:"id"`
	Name        string   `json:"name"`
	Description string   `json:"description"`
	Status      Status   `json:"status" enum:"ok,degraded,unavailable"`
	Impact      string   `json:"impact"`
	Checks      []string `json:"checks"`
}

// Summary counts features by derived status.
type Summary struct {
	OK          int `json:"ok"`
	Degraded    int `json:"degraded"`
	Unavailable int `json:"unavailable"`
}

// Report is the aggregated output returned by GET /api/v1/doctor and rendered
// by `quark doctor`.
type Report struct {
	CheckedAt time.Time `json:"checkedAt"`
	Summary   Summary   `json:"summary"`
	Features  []Feature `json:"features"`
	Checks    []Check   `json:"checks"`
}

// ProbeFunc executes a single dependency check bounded by ctx.
type ProbeFunc func(ctx context.Context) Check

// ProbeSpec pairs a check's stable metadata with the function that probes it.
type ProbeSpec struct {
	ID   string
	Name string
	Kind CheckKind
	Run  ProbeFunc
}

// FeatureSpec declares a user-facing capability and the check IDs it relies on.
type FeatureSpec struct {
	ID          string
	Name        string
	Description string
	Impact      string
	Checks      []string
}

// RunParams configures a doctor run. Zero values use the default feature list,
// host probes, DefaultProbeTimeout, and time.Now.
type RunParams struct {
	Ctx          context.Context
	Features     []FeatureSpec
	Probes       []ProbeSpec
	ProbeTimeout time.Duration
	Now          func() time.Time
	// GOOS overrides runtime.GOOS for OS-specific fix commands (primarily for tests).
	GOOS string
	// Optional server dependencies reused by default probes when non-nil.
	Lensfun  *photos.LensfunSource
	Settings *settingsutil.Store
	Remote   *settings.Manager
}

// RunResult wraps the generated doctor report.
type RunResult struct {
	Report Report
}

// Run executes every configured probe in parallel with a per-probe timeout and
// returns the assembled Report.
func Run(params RunParams) RunResult {
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	now := params.Now
	if now == nil {
		now = time.Now
	}
	timeout := params.ProbeTimeout
	if timeout <= 0 {
		timeout = DefaultProbeTimeout
	}
	featureSpecs := params.Features
	if featureSpecs == nil {
		featureSpecs = DefaultFeatures()
	}
	probeSpecs := params.Probes
	if probeSpecs == nil {
		probeSpecs = DefaultProbes(params)
	}

	checks := make([]Check, len(probeSpecs))
	var wg sync.WaitGroup
	for i, spec := range probeSpecs {
		wg.Add(1)
		go func(idx int, s ProbeSpec) {
			defer wg.Done()
			checks[idx] = runProbeWithTimeout(ctx, s, timeout)
		}(i, spec)
	}
	wg.Wait()

	byID := make(map[string]Check, len(checks))
	for _, ch := range checks {
		byID[ch.ID] = ch
	}

	features := make([]Feature, len(featureSpecs))
	var summary Summary
	for i, spec := range featureSpecs {
		checkIDs := slices.Clone(spec.Checks)
		if checkIDs == nil {
			checkIDs = []string{}
		}
		status := DeriveFeatureStatus(checkIDs, byID)
		switch status {
		case StatusOK:
			summary.OK++
		case StatusDegraded:
			summary.Degraded++
		case StatusUnavailable:
			summary.Unavailable++
		}
		features[i] = Feature{
			ID:          spec.ID,
			Name:        spec.Name,
			Description: spec.Description,
			Status:      status,
			Impact:      spec.Impact,
			Checks:      checkIDs,
		}
	}

	return RunResult{
		Report: Report{
			CheckedAt: now().UTC(),
			Summary:   summary,
			Features:  features,
			Checks:    checks,
		},
	}
}

// runProbeWithTimeout bounds a single probe by timeout even if spec.Run ignores
// context cancellation. A timed-out probe degrades only its own check.
func runProbeWithTimeout(parent context.Context, spec ProbeSpec, timeout time.Duration) Check {
	probeCtx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()

	done := make(chan Check, 1)
	go func() {
		if spec.Run == nil {
			done <- Check{
				ID:     spec.ID,
				Name:   spec.Name,
				Kind:   spec.Kind,
				Status: StatusUnavailable,
				Detail: "probe not configured",
			}
			return
		}
		done <- spec.Run(probeCtx)
	}()

	var result Check
	select {
	case result = <-done:
	case <-probeCtx.Done():
		result = Check{
			ID:     spec.ID,
			Name:   spec.Name,
			Kind:   spec.Kind,
			Status: StatusDegraded,
			Detail: fmt.Sprintf("check timed out after %s", timeout),
		}
	}

	if result.ID == "" {
		result.ID = spec.ID
	}
	if result.Name == "" {
		result.Name = spec.Name
	}
	if result.Kind == "" {
		result.Kind = spec.Kind
	}
	if !isValidStatus(result.Status) {
		result.Status = StatusUnavailable
	}
	return result
}

func isValidStatus(s Status) bool {
	return s == StatusOK || s == StatusDegraded || s == StatusUnavailable
}

func statusRank(s Status) int {
	switch s {
	case StatusOK:
		return 0
	case StatusDegraded:
		return 1
	case StatusUnavailable:
		return 2
	default:
		return 2
	}
}

// DeriveFeatureStatus returns the worst status among the referenced check IDs.
// A feature with no checks always reports StatusOK.
func DeriveFeatureStatus(checkIDs []string, byID map[string]Check) Status {
	worst := StatusOK
	for _, id := range checkIDs {
		ch, ok := byID[id]
		s := ch.Status
		if !ok {
			s = StatusUnavailable
		}
		if statusRank(s) > statusRank(worst) {
			worst = s
		}
	}
	return worst
}

// NewCacheParams configures an in-memory doctor report cache.
type NewCacheParams struct {
	// RunParams returns the RunParams used whenever the cache probes. Nil uses
	// default host RunParams.
	RunParams func() RunParams
}

// Cache holds the latest doctor report in memory so frequent polls (such as the
// Health page's 15s refresh) do not re-run host probes until a caller passes
// refresh=true.
type Cache struct {
	mu          sync.Mutex
	report      *Report
	buildParams func() RunParams
}

// NewCache creates a Cache that computes a doctor report lazily on first Get.
func NewCache(params NewCacheParams) *Cache {
	return &Cache{buildParams: params.RunParams}
}

// Get returns the cached report, probing lazily on first call or whenever
// refresh is true. Returned slices and Fix pointers are cloned so callers
// cannot mutate cached state.
func (c *Cache) Get(ctx context.Context, refresh bool) Report {
	c.mu.Lock()
	defer c.mu.Unlock()

	if !refresh && c.report != nil {
		return cloneReport(*c.report)
	}

	var p RunParams
	if c.buildParams != nil {
		p = c.buildParams()
	}
	if p.Ctx == nil {
		p.Ctx = ctx
	}
	rep := Run(p).Report
	c.report = &rep
	return cloneReport(rep)
}

func cloneReport(r Report) Report {
	out := r
	out.Features = make([]Feature, len(r.Features))
	for i, f := range r.Features {
		f.Checks = slices.Clone(f.Checks)
		if f.Checks == nil {
			f.Checks = []string{}
		}
		out.Features[i] = f
	}
	out.Checks = make([]Check, len(r.Checks))
	for i, ch := range r.Checks {
		if ch.Fix != nil {
			fixCopy := *ch.Fix
			ch.Fix = &fixCopy
		}
		out.Checks[i] = ch
	}
	return out
}
