package doctorutil

import (
	"context"
	"fmt"
	"runtime"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/settings"
	"github.com/autobutler-org/quark/internal/voice"
	"github.com/autobutler-org/quark/pkg/backup"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/shirou/gopsutil/v4/sensors"
)

// DefaultFeatures returns the user-facing capabilities reported by Quark.
// Feature IDs name capabilities rather than underlying dependencies so checks
// can change or shrink to empty when a feature becomes native.
func DefaultFeatures() []FeatureSpec {
	return []FeatureSpec{
		{
			ID:          "video.thumbnails",
			Name:        "Video thumbnails",
			Description: "Preview images for videos in Photos and Files.",
			Impact:      "Videos show a generic placeholder instead of a preview frame.",
			Checks:      []string{},
		},
		{
			ID:          "video.trim",
			Name:        "Video details & trimming",
			Description: "Inspect video metadata, trim clips, and convert formats.",
			Impact:      "Video metadata inspection and trimming are unavailable.",
			Checks:      []string{},
		},
		{
			ID:          "photos.raw",
			Name:        "RAW photo previews",
			Description: "Generate previews for camera RAW files that have no embedded JPEG preview.",
			Impact:      "Camera RAW files without an embedded preview cannot be rendered.",
			Checks:      []string{"raw.converter"},
		},
		{
			ID:          "photos.lens_correction",
			Name:        "Automatic lens correction",
			Description: "Correct lens distortion and vignetting using the lensfun profile database.",
			Impact:      "Automatic lens distortion and vignetting profiles are unavailable.",
			Checks:      []string{"data.lensfun"},
		},
		{
			ID:          "backups.snapshots",
			Name:        "Encrypted snapshot backups",
			Description: "Back up files and database dumps to an external backup drive.",
			Impact:      "Snapshot backups and restores cannot run until restic and PostgreSQL tools are installed.",
			Checks:      []string{"bin.restic", "bin.postgres_tools"},
		},
		{
			ID:          "backups.bundle",
			Name:        "Full server export & restore",
			Description: "Export or migrate this Quark installation and database to another machine.",
			Impact:      "Database export and restore bundles cannot run without PostgreSQL client tools.",
			Checks:      []string{"bin.postgres_tools"},
		},
		{
			ID:          "chat.voice",
			Name:        "Voice rooms",
			Description: "Talk to the people in a chat channel or direct message.",
			Impact:      "Nobody can join a voice room until LiveKit is installed.",
			Checks:      []string{"bin.livekit"},
		},
		{
			ID:          "storage.usb",
			Name:        "USB storage auto-mount",
			Description: "Automatically detect, mount, and monitor health of plugged-in USB drives.",
			Impact:      "Plugged-in USB drives will not be automatically detected or mounted.",
			Checks:      []string{"platform.udisks2"},
		},
		{
			ID:          "system.thermal",
			Name:        "Temperature monitoring",
			Description: "Read host hardware temperature sensors on the Health page.",
			Impact:      "Hardware temperature is not shown on the Health page.",
			Checks:      []string{"probe.thermal"},
		},
		{
			ID:          "remote.access",
			Name:        "Remote access",
			Description: "Reach this Quark securely from outside your home network over Tailscale.",
			Impact:      "Remote access cannot connect while the Tailscale daemon is unavailable.",
			Checks:      []string{"service.tailscaled"},
		},
	}
}

// DefaultProbes builds the host probes backing DefaultFeatures, reusing the
// existing probe helpers across Quark's domain packages.
func DefaultProbes(params RunParams) []ProbeSpec {
	goos := params.GOOS
	if goos == "" {
		goos = runtime.GOOS
	}
	lensfun := params.Lensfun
	if lensfun == nil {
		lensfun = photos.NewLensfunSource("")
	}

	return []ProbeSpec{
		{
			ID:   "raw.converter",
			Name: "RAW converter (dcraw or exiftool)",
			Kind: CheckKindBinary,
			Run: func(_ context.Context) Check {
				if name, path, ok := photos.FindRawConverter(); ok {
					return Check{
						Status: StatusOK,
						Detail: fmt.Sprintf("found %s at %s", name, path),
					}
				}
				return Check{
					Status: StatusDegraded,
					Detail: "neither dcraw nor exiftool found on PATH (embedded RAW previews still work)",
					Fix:    installFix(goos, "Install dcraw or exiftool", "dcraw", "dcraw", "https://exiftool.org/"),
				}
			},
		},
		{
			ID:   "data.lensfun",
			Name: "Lensfun profile database",
			Kind: CheckKindConfig,
			Run: func(_ context.Context) Check {
				if db := lensfun.DB(); db != nil && db.LensCount() > 0 {
					return Check{
						Status: StatusOK,
						Detail: fmt.Sprintf("%d lens profile(s) loaded", db.LensCount()),
					}
				}
				return Check{
					Status: StatusDegraded,
					Detail: "no lensfun XML profile database found",
					Fix:    installFix(goos, "Install the lensfun profile database", "liblensfun-data-v1", "lensfun", "https://lensfun.github.io/"),
				}
			},
		},
		{
			ID:   "bin.restic",
			Name: "restic",
			Kind: CheckKindBinary,
			Run: func(_ context.Context) Check {
				if path, err := backup.FindRestic(); err == nil {
					return Check{
						Status: StatusOK,
						Detail: fmt.Sprintf("found restic at %s", path),
					}
				}
				return Check{
					Status: StatusUnavailable,
					Detail: "not found on PATH",
					Fix:    installFix(goos, "Install restic", "restic", "restic", "https://restic.net/"),
				}
			},
		},
		{
			ID:   "bin.postgres_tools",
			Name: "PostgreSQL client tools",
			Kind: CheckKindBinary,
			Run: func(_ context.Context) Check {
				pgDump, pgRestore := backup.FindPostgresTools()
				switch {
				case pgDump != "" && pgRestore != "":
					return Check{
						Status: StatusOK,
						Detail: "found pg_dump and pg_restore on PATH",
					}
				case pgDump != "":
					return Check{
						Status: StatusDegraded,
						Detail: "found pg_dump, missing pg_restore on PATH",
						Fix:    installFix(goos, "Install PostgreSQL client tools", "postgresql-client", "libpq", "https://www.postgresql.org/download/"),
					}
				case pgRestore != "":
					return Check{
						Status: StatusDegraded,
						Detail: "found pg_restore, missing pg_dump on PATH",
						Fix:    installFix(goos, "Install PostgreSQL client tools", "postgresql-client", "libpq", "https://www.postgresql.org/download/"),
					}
				default:
					return Check{
						Status: StatusUnavailable,
						Detail: "pg_dump and pg_restore not found on PATH",
						Fix:    installFix(goos, "Install PostgreSQL client tools", "postgresql-client", "libpq", "https://www.postgresql.org/download/"),
					}
				}
			},
		},
		{
			ID:   "bin.livekit",
			Name: "LiveKit server",
			Kind: CheckKindBinary,
			Run: func(ctx context.Context) Check {
				path, version, err := voice.Find(ctx)
				if err == nil {
					return Check{
						Status: StatusOK,
						Detail: fmt.Sprintf("found livekit-server %s at %s", version, path),
					}
				}
				return Check{
					Status: StatusUnavailable,
					Detail: err.Error(),
					Fix: installFix(goos, "Install livekit-server "+voice.MinVersion+" or later in the 1.x line, and put it on PATH",
						"", "livekit", "https://github.com/livekit/livekit/releases"),
				}
			},
		},
		{
			ID:   "platform.udisks2",
			Name: "UDisks2",
			Kind: CheckKindPlatform,
			Run: func(ctx context.Context) Check {
				if err := storageutil.ProbeUDisks(ctx); err == nil {
					return Check{
						Status: StatusOK,
						Detail: "UDisks2 D-Bus service reachable",
					}
				}
				if goos != "linux" {
					return Check{
						Status: StatusUnavailable,
						Detail: fmt.Sprintf("USB auto-mount requires Linux with UDisks2 (running on %s)", goos),
						Fix: &Fix{
							Summary: "Run Quark on Linux with UDisks2 for automatic USB drive mounting",
						},
					}
				}
				return Check{
					Status: StatusUnavailable,
					Detail: "UDisks2 D-Bus service not reachable",
					Fix: &Fix{
						Summary: "Install and start udisks2",
						Command: "sudo apt install udisks2 && sudo systemctl enable --now udisks2",
					},
				}
			},
		},
		{
			ID:   "probe.thermal",
			Name: "Thermal sensors",
			Kind: CheckKindProbe,
			Run: func(ctx context.Context) Check {
				temps, err := sensors.TemperaturesWithContext(ctx)
				if err == nil {
					var maxTemp float64
					reporting := 0
					for _, t := range temps {
						if t.Temperature > 0 {
							reporting++
							if t.Temperature > maxTemp {
								maxTemp = t.Temperature
							}
						}
					}
					if reporting > 0 {
						return Check{
							Status: StatusOK,
							Detail: fmt.Sprintf("%d thermal sensor(s) reporting (hottest %.1f°C)", reporting, maxTemp),
						}
					}
				}
				fix := &Fix{
					Summary: "Thermal sensors are not exposed by this host environment",
				}
				if goos == "linux" {
					fix = &Fix{
						Summary: "Install and configure lm-sensors to expose host temperature",
						Command: "sudo apt install lm-sensors && sudo sensors-detect --auto",
					}
				}
				return Check{
					Status: StatusUnavailable,
					Detail: "no thermal sensors detected",
					Fix:    fix,
				}
			},
		},
		{
			ID:   "service.tailscaled",
			Name: "Tailscale daemon",
			Kind: CheckKindConfig,
			Run: func(ctx context.Context) Check {
				state, err := settings.ProbeTailscaled(ctx)
				if err != nil {
					fix := installFix(goos, "Install and start tailscaled", "tailscale", "tailscale", "https://tailscale.com/download")
					if goos == "linux" {
						fix.Command = "sudo apt install tailscale && sudo systemctl enable --now tailscaled"
					}
					return Check{
						Status: StatusUnavailable,
						Detail: "tailscaled daemon not reachable",
						Fix:    fix,
					}
				}
				if params.Settings != nil && params.Settings.GetRemoteAccess() && params.Remote != nil {
					st := params.Remote.Status()
					if !st.Connected {
						detail := fmt.Sprintf("tailscaled reachable (state: %s)", state)
						if st.Error != "" {
							detail = st.Error
						}
						return Check{
							Status: StatusDegraded,
							Detail: detail,
							Fix: &Fix{
								Summary: "Check Remote Access status in Settings",
							},
						}
					}
				}
				detail := "tailscaled daemon reachable"
				if state != "" {
					detail = fmt.Sprintf("tailscaled daemon reachable (state: %s)", state)
				}
				return Check{
					Status: StatusOK,
					Detail: detail,
				}
			},
		},
	}
}

func installFix(goos, summary, aptPkg, brewPkg, url string) *Fix {
	fix := &Fix{
		Summary: summary,
		URL:     url,
	}
	switch goos {
	case "linux":
		if aptPkg != "" {
			fix.Command = "sudo apt install " + aptPkg
		}
	case "darwin":
		if brewPkg != "" {
			fix.Command = "brew install " + brewPkg
		}
	}
	return fix
}
