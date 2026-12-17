package doctor_test

import (
	"bytes"
	"context"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/cmd/quark/doctor"
	"github.com/autobutler-org/quark/pkg/util/doctorutil"
)

func TestDoctorCmd_PrintsReportAndExitsZeroWhenDependenciesMissing(t *testing.T) {
	var buf bytes.Buffer
	cmd := doctor.CmdWithParams(doctorutil.RunParams{
		Now: func() time.Time { return time.Date(2026, 8, 28, 22, 10, 0, 0, time.UTC) },
		Features: []doctorutil.FeatureSpec{
			{
				ID:          "backups.snapshots",
				Name:        "Encrypted snapshot backups",
				Description: "Back up files.",
				Impact:      "Snapshot backups cannot run.",
				Checks:      []string{"bin.restic"},
			},
		},
		Probes: []doctorutil.ProbeSpec{
			{
				ID:   "bin.restic",
				Name: "restic",
				Kind: doctorutil.CheckKindBinary,
				Run: func(_ context.Context) doctorutil.Check {
					return doctorutil.Check{
						Status: doctorutil.StatusUnavailable,
						Detail: "not found on PATH",
						Fix: &doctorutil.Fix{
							Summary: "Install restic",
							Command: "sudo apt install restic",
						},
					}
				},
			},
		},
	})
	cmd.SetOut(&buf)
	cmd.SetErr(&buf)

	if err := cmd.Execute(); err != nil {
		t.Fatalf("quark doctor returned error %v, want nil (always exit 0)", err)
	}

	out := buf.String()
	for _, want := range []string{
		"0 ok, 0 degraded, 1 unavailable",
		"[UNAVAILABLE] Encrypted snapshot backups",
		"Run: sudo apt install restic",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("output missing %q\nOutput:\n%s", want, out)
		}
	}
}
