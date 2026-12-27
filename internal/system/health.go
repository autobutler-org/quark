package system

import (
	"context"
	"database/sql"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/danielgtaylor/huma/v2"
	"github.com/shirou/gopsutil/v4/cpu"
	"github.com/shirou/gopsutil/v4/disk"
	"github.com/shirou/gopsutil/v4/load"
	"github.com/shirou/gopsutil/v4/mem"
	"github.com/shirou/gopsutil/v4/sensors"
	"log/slog"
	"net/http"
	"os"
	"slices"
	"sync"
	"sync/atomic"
	"time"
)

// HealthJSON is the response for the health endpoint.
type HealthJSON struct {
	Healthy            bool      `json:"healthy"`
	Alerts             []string  `json:"alerts"`
	CPUPercent         float64   `json:"cpuPercent"`
	CPUCorePercents    []float64 `json:"cpuCorePercents"`
	CPUCoreCount       int       `json:"cpuCoreCount"`
	MemPercent         float64   `json:"memPercent"`
	MemUsedBytes       uint64    `json:"memUsedBytes"`
	MemTotalBytes      uint64    `json:"memTotalBytes"`
	DiskPercent        float64   `json:"diskPercent"`
	DiskUsedBytes      uint64    `json:"diskUsedBytes"`
	DiskTotalBytes     uint64    `json:"diskTotalBytes"`
	TemperatureCelsius float64   `json:"temperatureCelsius"`
	// Hostname is the OS hostname of the quark device.
	// Clients can use this to display the device's LAN name (e.g. quark.local).
	Hostname string `json:"hostname"`
	// InstanceID names the process that answered, as it does in its log and
	// its job rows, so behind a load balancer the answer traces to one of them.
	InstanceID string `json:"instanceId"`
}

func (r *healthRouter) getHealth(ctx context.Context, _ *struct{}) (*healthOutput, error) {
	status := r.deps.Collector.CurrentHealth()
	if r.deps.Database != nil {
		CheckDatabase(ctx, r.deps.Database.Db, &status)
	}
	alerts := status.Alerts
	if alerts == nil {
		alerts = []string{}
	}
	corePercents := status.CPUCorePercents
	if corePercents == nil {
		corePercents = []float64{}
	}
	return &healthOutput{
		Body: HealthJSON{
			Healthy:            status.Healthy,
			Alerts:             alerts,
			CPUPercent:         status.CPUPercent,
			CPUCorePercents:    corePercents,
			CPUCoreCount:       len(corePercents),
			MemPercent:         status.MemPercent,
			MemUsedBytes:       status.MemUsedBytes,
			MemTotalBytes:      status.MemTotalBytes,
			DiskPercent:        status.DiskPercent,
			DiskUsedBytes:      status.DiskUsedBytes,
			DiskTotalBytes:     status.DiskTotalBytes,
			TemperatureCelsius: status.TemperatureCelsius,
			Hostname:           status.Hostname,
			InstanceID:         storageutil.InstanceID(),
		},
	}, nil
}

// ProbeJSON is the response for liveness and readiness probes.
type ProbeJSON struct {
	Status string `json:"status"`
}

func (r *healthRouter) getLive(_ context.Context, _ *struct{}) (*probeOutput, error) {
	return &probeOutput{Body: ProbeJSON{Status: "ok"}}, nil
}

func (r *healthRouter) getReady(ctx context.Context, _ *struct{}) (*probeOutput, error) {
	if r.deps.Ready != nil && !r.deps.Ready.Load() {
		return nil, huma.Error503ServiceUnavailable("server is not ready")
	}
	if r.deps.Database == nil || r.deps.Database.Db == nil {
		return nil, huma.Error503ServiceUnavailable("database is not initialized")
	}
	pingCtx, cancel := context.WithTimeout(ctx, databasePingTimeout)
	defer cancel()
	if err := r.deps.Database.Db.PingContext(pingCtx); err != nil {
		slog.Warn("health: readiness probe database ping failed", "error", err)
		return nil, huma.Error503ServiceUnavailable("database is not answering")
	}
	return &probeOutput{Body: ProbeJSON{Status: "ok"}}, nil
}

// HealthDeps holds the dependencies used by the health healthRouter.
type HealthDeps struct {
	Collector *Collector
	Database  *db.DatabaseSqlc
	// Ready gates GET /health/ready (#2970): false during startup and once
	// graceful shutdown starts. Nil skips the lifecycle gate (tests).
	Ready *atomic.Bool
}

func NewHealthRouter(deps HealthDeps) serverutil.Router {
	return &healthRouter{deps: deps}
}

type healthRouter struct {
	deps HealthDeps
}

type healthOutput struct {
	Body HealthJSON
}

type probeOutput struct {
	Body ProbeJSON
}

func (r *healthRouter) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.HumaRoute(
			huma.Operation{
				Method:      http.MethodGet,
				Path:        "/health",
				Summary:     "Get system health status",
				Description: "Returns current hardware health: CPU, memory, disk usage and temperature. Sets healthy=false with alert messages when any metric exceeds its critical threshold, or when the PostgreSQL database does not answer a ping within 2 seconds.",
				Tags:        []string{"health"},
			},
			r.getHealth,
		),
		serverutil.HumaRoute(
			huma.Operation{
				Method:      http.MethodGet,
				Path:        "/health/live",
				Summary:     "Liveness probe",
				Description: "Returns 200 OK as soon as the HTTP listener is accepting connections. Needs no session.",
				Tags:        []string{"health"},
			},
			r.getLive,
			serverutil.WithAuthExempt(),
		),
		serverutil.HumaRoute(
			huma.Operation{
				Method:      http.MethodGet,
				Path:        "/health/ready",
				Summary:     "Readiness probe",
				Description: "Returns 200 OK once startup and migrations have completed, the PostgreSQL database answers a ping, and the server is not draining for shutdown; returns 503 Service Unavailable otherwise. Needs no session.",
				Tags:        []string{"health"},
				Errors:      []int{http.StatusServiceUnavailable},
			},
			r.getReady,
			serverutil.WithAuthExempt(),
		),
	}
}

const (
	// Alert thresholds
	TempCriticalCelsius  = 80.0 // Pi 5 throttle point
	CPUCriticalPercent   = 90.0
	MemCriticalPercent   = 95.0
	DiskCriticalPercent  = 90.0
	CPUSustainedDuration = 60 * time.Second
)

// HealthStatus summarizes the current alert state for the health indicator.
type HealthStatus struct {
	Healthy            bool
	Alerts             []string
	CPUPercent         float64
	CPUCorePercents    []float64 // per-core utilization
	MemPercent         float64
	MemUsedBytes       uint64
	MemTotalBytes      uint64
	DiskPercent        float64
	DiskUsedBytes      uint64
	DiskTotalBytes     uint64
	TemperatureCelsius float64 // highest thermal zone reading, 0 if unavailable
	Hostname           string  // the host's name, empty if unavailable
}

// Collector samples host hardware metrics for the health endpoint.
// One Collector serves every /health request, so its state is behind mu.
type Collector struct {
	mu           sync.Mutex
	cpuHighSince *time.Time
	sample       HealthStatus
	sampledAt    time.Time
	// now and read stand in for the clock and the host in tests; nil means
	// time.Now and readHost.
	now  func() time.Time
	read func() HealthStatus
}

// sampleTTL is how long a read of the host is served. Clients poll every
// 15 s, so a few seconds is never stale to them.
const sampleTTL = 5 * time.Second

// Register creates a new Collector. Call this once at startup.
func Register() (*Collector, error) {
	return &Collector{}, nil
}

// The applyXThreshold helpers hold the alerting rules, split out from the
// gopsutil sampling in readHost so they can be tested without a machine
// that is genuinely at 95% memory or 80°C. Each mutates status in place,
// clearing Healthy and appending an alert when its limit is breached.

// CurrentHealth returns the host's state, read at most once per sampleTTL.
// Every open Files page asks on each refresh, and a read sleeps 100 ms and
// walks sysfs, which the kernel serializes: read per call, a hundred clients
// queued for seconds (#2750). Callers that arrive during a read wait for it
// and share it.
func (c *Collector) CurrentHealth() HealthStatus {
	c.mu.Lock()
	defer c.mu.Unlock()
	now := time.Now
	if c.now != nil {
		now = c.now
	}
	if c.sampledAt.IsZero() || now().Sub(c.sampledAt) >= sampleTTL {
		read := c.readHost
		if c.read != nil {
			read = c.read
		}
		c.sample = read()
		c.sampledAt = now()
	}
	status := c.sample
	status.Alerts = slices.Clone(status.Alerts)
	status.CPUCorePercents = slices.Clone(status.CPUCorePercents)
	return status
}

// databasePingTimeout bounds how long a health check waits on the database.
// One that has not answered a ping by now is down or unreachable.
const databasePingTimeout = 2 * time.Second

// CheckDatabase pings sqlDB and, when it does not answer within
// databasePingTimeout, clears status.Healthy and adds an alert. It is read on
// every call, not cached with the host sample: a database that has gone away
// should show at once.
func CheckDatabase(ctx context.Context, sqlDB *sql.DB, status *HealthStatus) {
	ctx, cancel := context.WithTimeout(ctx, databasePingTimeout)
	defer cancel()
	if err := sqlDB.PingContext(ctx); err != nil {
		slog.Warn("health: the database is not answering", "backend", "PostgreSQL", "error", err)
		status.Healthy = false
		status.Alerts = append(status.Alerts, "The PostgreSQL database is not answering")
	}
}

// applyCPUThreshold implements the sustained-load rule: CPU must stay at or
// above CPUCriticalPercent for longer than CPUSustainedDuration before it
// alerts, so a brief spike does not mark the host unhealthy. Returns the
// updated "high since" marker — nil once CPU drops back below the limit.
func applyCPUThreshold(status *HealthStatus, cpuPercent float64, highSince *time.Time, now time.Time) *time.Time {
	if cpuPercent < CPUCriticalPercent {
		return nil
	}
	if highSince == nil {
		return &now
	}
	if now.Sub(*highSince) >= CPUSustainedDuration {
		status.Healthy = false
		status.Alerts = append(status.Alerts,
			fmt.Sprintf("CPU sustained above %.0f%% for >%s", CPUCriticalPercent, CPUSustainedDuration))
	}
	return highSince
}

// applyMemThreshold alerts when memory use reaches MemCriticalPercent.
func applyMemThreshold(status *HealthStatus, memPercent float64) {
	if memPercent >= MemCriticalPercent {
		status.Healthy = false
		status.Alerts = append(status.Alerts,
			fmt.Sprintf("Memory usage critical: %.1f%%", memPercent))
	}
}

// applyDiskThreshold alerts when use of the data directory's filesystem
// reaches DiskCriticalPercent.
func applyDiskThreshold(status *HealthStatus, diskPercent float64) {
	if diskPercent >= DiskCriticalPercent {
		status.Healthy = false
		status.Alerts = append(status.Alerts,
			fmt.Sprintf("Disk usage critical: %.1f%%", diskPercent))
	}
}

// applyTempThreshold alerts when the hottest thermal zone reaches
// TempCriticalCelsius (the Pi 5 throttle point).
func applyTempThreshold(status *HealthStatus, tempCelsius float64) {
	if tempCelsius >= TempCriticalCelsius {
		status.Healthy = false
		status.Alerts = append(status.Alerts,
			fmt.Sprintf("Temperature critical: %.1f°C", tempCelsius))
	}
}

// readHost samples the host through gopsutil. The caller holds c.mu, which
// guards cpuHighSince.
func (c *Collector) readHost() HealthStatus {
	status := HealthStatus{Healthy: true}
	status.Hostname, _ = os.Hostname()

	// CPU
	if cores, err := cpu.Percent(100*time.Millisecond, true); err == nil {
		status.CPUCorePercents = cores
	} else {
		slog.Warn("system metrics: cpu.Percent (per-core) failed", "err", err)
	}
	if agg, err := cpu.Percent(0, false); err == nil && len(agg) > 0 {
		status.CPUPercent = agg[0]
		c.cpuHighSince = applyCPUThreshold(&status, agg[0], c.cpuHighSince, time.Now())
	} else {
		slog.Warn("system metrics: cpu.Percent (aggregate) failed", "err", err)
	}

	// Memory
	if v, err := mem.VirtualMemory(); err == nil {
		status.MemPercent = v.UsedPercent
		status.MemUsedBytes = v.Used
		status.MemTotalBytes = v.Total
		applyMemThreshold(&status, v.UsedPercent)
	} else {
		slog.Warn("system metrics: mem.VirtualMemory failed", "err", err)
	}

	// Disk: the filesystem holding the data directory, the one the Devices
	// page sizes the internal device from, so the two agree when the data
	// directory is a mount of its own (#2467).
	if usage, err := disk.Usage(storageutil.DataFilesystemPath()); err == nil {
		status.DiskPercent = usage.UsedPercent
		status.DiskUsedBytes = usage.Used
		status.DiskTotalBytes = usage.Total
		applyDiskThreshold(&status, usage.UsedPercent)
	} else {
		slog.Warn("system metrics: disk.Usage failed", "err", err)
	}

	// Temperature (highest reading across all thermal zones)
	if temps, err := sensors.SensorsTemperatures(); err == nil {
		var maxTemp float64
		for _, t := range temps {
			if t.Temperature > maxTemp {
				maxTemp = t.Temperature
			}
		}
		status.TemperatureCelsius = maxTemp
		applyTempThreshold(&status, maxTemp)
	}
	// Temperature failure is non-fatal: not available in all environments.

	// Load averages — informational only, no alert threshold
	if avg, err := load.Avg(); err != nil {
		slog.Warn("system metrics: load.Avg failed", "err", err)
	} else {
		_ = avg // available if callers want to extend HealthStatus later
	}

	return status
}
