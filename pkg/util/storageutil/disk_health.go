// cspell:words udisks nvme mmcblk

package storageutil

import (
	"context"
	"path"
	"regexp"
	"strings"
	"sync"
	"time"
)

const (
	// HealthHealthy means SMART was read and nothing in it calls for action.
	HealthHealthy = "healthy"
	// HealthWatch means the drive is readable and shows wear or a small fault.
	// Assigning it a role does not require acknowledgment.
	HealthWatch = "watch"
	// HealthReplaceSoon means the drive is failing or close to it. Assigning
	// it default storage or a backup role requires acknowledgment.
	HealthReplaceSoon = "replace-soon"
	// HealthUnknown means SMART could not be read. It is never a healthy drive.
	HealthUnknown = "unknown"

	// SmartPassed and SmartFailed are the overall SMART status, when one was read.
	SmartPassed = "passed"
	SmartFailed = "failed"

	// MediaSpinning is a rotating disk. MediaSolidState is an SSD or NVMe drive.
	MediaSpinning   = "spinning"
	MediaSolidState = "solid-state"

	// ReasonHealthy is the one sentence for a drive SMART says is fine.
	ReasonHealthy = "This drive reports that it is healthy."
	// ReasonWatchSectors is the one sentence when sectors have been reallocated
	// and the drive has not failed.
	ReasonWatchSectors = "This drive has reallocated sectors. Keep an eye on it."
	// ReasonWatchHours is the one sentence for high power-on hours. It says
	// heavily used and does not invent a manufacture year.
	ReasonWatchHours = "This drive is heavily used. Keep an eye on it."
	// ReasonWatchWear is the one sentence when a solid-state drive has used
	// much of its rated life and has not failed.
	ReasonWatchWear = "This drive has used much of its solid-state life. Keep an eye on it."
	// ReasonReplaceFailed is the one sentence when SMART says the drive is failing.
	ReasonReplaceFailed = "This drive is failing. Replace it soon."
	// ReasonReplaceSectors is the one sentence when sectors are waiting to be
	// reallocated or could not be corrected.
	ReasonReplaceSectors = "This drive has sectors waiting to be reallocated. Replace it soon."
	// ReasonReplaceWear is the one sentence when a solid-state drive has used
	// up its rated life.
	ReasonReplaceWear = "This drive has used up its solid-state life. Replace it soon."
	// ReasonToolMissing is the one sentence when the udisks2 service is not
	// reachable on the host. The device list still loads.
	ReasonToolMissing = "Drive health could not be read because the health tool is not installed."
	// ReasonUnreadable is the one sentence when udisks2 ran but SMART did not
	// come back, including a USB bridge that rejects SATA passthrough.
	ReasonUnreadable = "Drive health could not be read."

	// heavilyUsedHours is power-on time that marks a drive heavily used.
	// SMART reports hours powered on, not a manufacture date.
	heavilyUsedHours = 40000
	// ssdWatchPercent and ssdReplacePercent are NVMe percentage-used thresholds.
	ssdWatchPercent   = 50
	ssdReplacePercent = 90

	// healthCacheTTL is how long a verdict is reused. Health changes slowly,
	// so the device list does not re-query udisks2 on every request.
	healthCacheTTL = 15 * time.Minute
	// healthReadTimeout bounds one drive's udisks2 SMART query.
	healthReadTimeout = 30 * time.Second
)

// wholeDiskName matches standard Linux whole-disk block device names after
// partition suffixes are stripped.
var wholeDiskName = regexp.MustCompile(`^(sd[a-z]{1,2}|vd[a-z]|xvd[a-z]|nvme[0-9]{1,2}n[0-9]|mmcblk[0-9]{1,2})$`)

// DiskHealth is one drive's health verdict and the SMART detail behind it.
// Verdict is healthy, watch, replace-soon, or unknown. Reason is one sentence.
// Counts and temperature are nil when that reading was not in the report.
type DiskHealth struct {
	Verdict            string `json:"verdict"`
	Reason             string `json:"reason"`
	SmartStatus        string `json:"smartStatus,omitempty"`
	ReallocatedSectors *int64 `json:"reallocatedSectors,omitempty"`
	PendingSectors     *int64 `json:"pendingSectors,omitempty"`
	PowerOnHours       *int64 `json:"powerOnHours,omitempty"`
	TemperatureCelsius *int   `json:"temperatureCelsius,omitempty"`
	Media              string `json:"media,omitempty"`
	LinkSpeed          string `json:"linkSpeed,omitempty"`
	// WorseThanDefault is set by the device list when this drive's verdict is
	// worse than the drive that currently holds default storage. The order is
	// healthy, then watch, then unknown, then replace soon. It is left false
	// when this drive is the default, or when no default is assigned.
	WorseThanDefault bool `json:"worseThanDefault,omitempty"`
}

// UnknownDiskHealth is the verdict when a read was not attempted or produced
// nothing. It is Unknown, never Healthy.
func UnknownDiskHealth() DiskHealth {
	return DiskHealth{Verdict: HealthUnknown, Reason: ReasonUnreadable}
}

// HealthRank orders verdicts from best to worst: healthy, watch, unknown,
// replace soon. An unrecognized verdict ranks with unknown, so it is not healthy.
func HealthRank(verdict string) int {
	switch verdict {
	case HealthHealthy:
		return 0
	case HealthWatch:
		return 1
	case HealthReplaceSoon:
		return 3
	default:
		return 2
	}
}

// ReadDriveHealth reads one drive's SMART health via udisks2. It always
// returns a verdict: an unavailable service or unreadable drive is Unknown
// rather than an error, so a device list still loads.
func ReadDriveHealth(ctx context.Context, devicePath string) DiskHealth {
	if ctx == nil {
		ctx = context.Background()
	}
	ctx, cancel := context.WithTimeout(ctx, healthReadTimeout)
	defer cancel()
	if strings.TrimSpace(devicePath) == "" {
		return UnknownDiskHealth()
	}
	return defaultUDisks.ReadDriveHealth(ctx, devicePath)
}

// CachedDriveHealth is ReadDriveHealth through a process-wide cache that
// refreshes every healthCacheTTL. The returned pointer is a copy; callers may
// set WorseThanDefault on it.
func CachedDriveHealth(ctx context.Context, devicePath string) *DiskHealth {
	health := defaultHealthCache.get(ctx, devicePath, ReadDriveHealth)
	return &health
}

// wholeDisk normalizes a Linux partition path to its whole-disk path:
// /dev/sda1 and /dev/nvme0n1p2 become /dev/sda and /dev/nvme0n1. A path that
// is not a recognized Linux disk name returns empty.
func wholeDisk(devicePath string) string {
	if !strings.HasPrefix(devicePath, "/dev/") || strings.Contains(devicePath, "..") {
		return ""
	}
	base := trimDiskPartition(path.Base(devicePath))
	if !wholeDiskName.MatchString(base) {
		return ""
	}
	return "/dev/" + base
}

func trimDiskPartition(base string) string {
	if strings.HasPrefix(base, "nvme") || strings.HasPrefix(base, "mmcblk") {
		if i := strings.LastIndex(base, "p"); i > 0 && allDigits(base[i+1:]) {
			return base[:i]
		}
		return base
	}
	i := 0
	for i < len(base) && base[i] >= 'a' && base[i] <= 'z' {
		i++
	}
	if i == 0 || (i < len(base) && !allDigits(base[i:])) {
		return ""
	}
	return base[:i]
}

func allDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func int64Ptr(v int64) *int64 { return &v }

func intPtr(v int) *int { return &v }

type healthCache struct {
	ttl time.Duration
	now func() time.Time
	mu  sync.Mutex
	// entries is keyed by the device path the caller passed, before whole-disk
	// normalization, so two partitions of one disk share nothing by accident
	// of a path we failed to fold.
	entries map[string]healthCacheEntry
}

type healthCacheEntry struct {
	health DiskHealth
	at     time.Time
}

var defaultHealthCache = &healthCache{ttl: healthCacheTTL, now: time.Now}

func (c *healthCache) get(ctx context.Context, devicePath string, read func(context.Context, string) DiskHealth) DiskHealth {
	if strings.TrimSpace(devicePath) == "" {
		return UnknownDiskHealth()
	}
	if ctx == nil {
		ctx = context.Background()
	}
	now := c.now()
	c.mu.Lock()
	if entry, ok := c.entries[devicePath]; ok && now.Sub(entry.at) < c.ttl {
		health := entry.health
		c.mu.Unlock()
		return health
	}
	c.mu.Unlock()

	health := read(ctx, devicePath)
	if ctx.Err() != nil {
		return health
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.entries == nil {
		c.entries = map[string]healthCacheEntry{}
	}
	c.entries[devicePath] = healthCacheEntry{health: health, at: c.now()}
	return health
}
