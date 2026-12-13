// cspell:words udisks nvme mmcblk

package storageutil

import (
	"context"
	"regexp"
	"strings"
	"testing"
	"time"
)

func TestReadDriveHealth_EmptyPathIsUnknown(t *testing.T) {
	got := ReadDriveHealth(context.Background(), "   ")
	if got.Verdict != HealthUnknown || got.Reason != ReasonUnreadable {
		t.Fatalf("empty path = %+v, want unknown", got)
	}
}

func TestReadDriveHealth_UsesDefaultUDisksClient(t *testing.T) {
	saved := defaultUDisks
	t.Cleanup(func() { defaultUDisks = saved })

	const drivePath = "/org/freedesktop/UDisks2/drives/Test_HDD"
	defaultUDisks = newUDisksClient(&fakeUDisksTransport{
		objects: udisksObjectMap{
			drivePath: {
				udisksIfaceDrive: {"RotationRate": int32(7200)},
				udisksIfaceDriveATA: {
					"SmartSupported":      true,
					"SmartEnabled":        true,
					"SmartUpdated":        uint64(1700000000),
					"SmartFailing":        false,
					"SmartPowerOnSeconds": uint64(60000 * 3600),
				},
			},
			"/org/freedesktop/UDisks2/block_devices/sda": {
				udisksIfaceBlock: {
					"Device": nulBytes("/dev/sda"),
					"Drive":  drivePath,
				},
			},
		},
	})

	health := ReadDriveHealth(context.Background(), "/dev/sda1")
	if health.Verdict != HealthWatch || health.Reason != ReasonWatchHours {
		t.Fatalf("health = %+v, want watch for power-on hours", health)
	}
	if !strings.Contains(health.Reason, "heavily used") {
		t.Fatalf("reason = %q, want heavily used", health.Reason)
	}
	if regexp.MustCompile(`\b(19|20)\d{2}\b`).MatchString(health.Reason) {
		t.Fatalf("reason %q invents a manufacture year", health.Reason)
	}
}

func TestWholeDisk(t *testing.T) {
	cases := map[string]string{
		"/dev/sda1":      "/dev/sda",
		"/dev/sda":       "/dev/sda",
		"/dev/nvme0n1p2": "/dev/nvme0n1",
		"/dev/mmcblk0p1": "/dev/mmcblk0",
		"/dev/vda2":      "/dev/vda",
		"/dev/disk3s5":   "",
		"/tmp/sda":       "",
		"":               "",
	}
	for p, want := range cases {
		if got := wholeDisk(p); got != want {
			t.Errorf("wholeDisk(%q) = %q, want %q", p, got, want)
		}
	}
}

func TestHealthCacheRefreshesSlowly(t *testing.T) {
	now := time.Date(2026, 4, 1, 12, 0, 0, 0, time.UTC)
	cache := &healthCache{ttl: healthCacheTTL, now: func() time.Time { return now }}
	reads := 0
	read := func(context.Context, string) DiskHealth {
		reads++
		return DiskHealth{Verdict: HealthHealthy, Reason: ReasonHealthy}
	}
	first := cache.get(context.Background(), "/dev/sda", read)
	second := cache.get(context.Background(), "/dev/sda", read)
	if reads != 1 || first.Verdict != HealthHealthy || second.Verdict != HealthHealthy {
		t.Fatalf("reads = %d, first %+v, second %+v, want one cached read", reads, first, second)
	}
	now = now.Add(healthCacheTTL + time.Second)
	cache.get(context.Background(), "/dev/sda", read)
	if reads != 2 {
		t.Fatalf("reads = %d, want a refresh after the TTL", reads)
	}
}

func TestHealthRank_UnknownIsNotHealthy(t *testing.T) {
	if HealthRank(HealthUnknown) <= HealthRank(HealthHealthy) {
		t.Fatal("unknown ranked as healthy or better")
	}
	if HealthRank("bogus") != HealthRank(HealthUnknown) {
		t.Fatal("unrecognized verdict should rank with unknown")
	}
}
