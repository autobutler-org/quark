package v0_health

import (
	"context"

	"github.com/autobutler-org/quark/pkg/util/healthutil"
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
}

func (r *router) getHealth(ctx context.Context, _ *struct{}) (*healthOutput, error) {
	status := r.deps.Collector.CurrentHealth()
	if r.deps.Database != nil {
		healthutil.CheckDatabase(ctx, r.deps.Database.Db, &status)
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
		},
	}, nil
}
