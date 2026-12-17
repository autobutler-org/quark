package deviceutil

import (
	"context"
	"errors"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func newTestDBWithRoles(t *testing.T) db.Querier {
	t.Helper()
	return dbtest.NewDB(t).Queries
}

func TestSetRole_RejectsUnknownRole(t *testing.T) {
	for _, role := range []string{"admin", ""} {
		t.Run(role, func(t *testing.T) {
			var invalidErr *InvalidRequestError
			_, err := SetRole(SetRoleParams{
				Ctx:  context.Background(),
				Role: role,
			})
			if !errors.As(err, &invalidErr) {
				t.Fatalf("SetRole(role=%q) = %v, want *InvalidRequestError", role, err)
			}
		})
	}
}

func TestSetRole_DefaultStorageReplacesPreviousDefault(t *testing.T) {
	queries := adminForRole(t)
	ctx := context.Background()
	usb1 := healthDevice("USB-001", "/dev/sdb1")
	usb2 := healthDevice("USB-002", "/dev/sdc1")
	usb3 := healthDevice("USB-003", "/dev/sdd1")
	storage := storageutil.NewStorageService(healthDetector{devices: []storageutil.Device{usb1, usb2, usb3}})
	healthy := func(storageutil.Device) *storageutil.DiskHealth {
		h := storageutil.DiskHealth{Verdict: storageutil.HealthHealthy, Reason: storageutil.ReasonHealthy}
		return &h
	}
	assign := func(serial, role string) {
		t.Helper()
		if _, err := SetRole(SetRoleParams{
			Ctx:      ctx,
			Queries:  queries,
			Storage:  storage,
			Serial:   serial,
			Role:     role,
			Username: "admin",
			Password: dbtest.AuthKey("mypassword"),
			Health:   healthy,
		}); err != nil {
			t.Fatalf("SetRole(%s, %s): %v", serial, role, err)
		}
	}

	assign("USB-001", "default-storage")
	assign("USB-003", "snapshot-backup")
	assign("USB-002", "default-storage")

	for serial, want := range map[string]string{
		"USB-001": RoleUnassigned,
		"USB-002": "default-storage",
		"USB-003": "snapshot-backup",
	} {
		got, err := queries.GetDeviceRole(ctx, serial)
		if err != nil || got != want {
			t.Errorf("GetDeviceRole(%s) = %q, %v; want %q", serial, got, err, want)
		}
	}
}

// TestSetRole_RawPasswordIsAppTooOld checks the re-confirmation passes a raw
// password's ErrAppTooOld through unwrapped, so the handler answers an old app
// with 426 rather than 401 (#2430).
func TestSetRole_RawPasswordIsAppTooOld(t *testing.T) {
	params := SetRoleParams{
		Ctx:      context.Background(),
		Queries:  newTestDBWithRoles(t),
		Role:     RoleUnassigned,
		Username: "admin",
		Password: "admin-password",
	}
	if _, err := SetRole(params); !errors.Is(err, authutil.ErrAppTooOld) {
		t.Fatalf("raw password = %v, want ErrAppTooOld", err)
	}
	params.Password = dbtest.AuthKey("admin-password")
	var unauthorized *UnauthorizedError
	if _, err := SetRole(params); !errors.As(err, &unauthorized) {
		t.Fatalf("unknown account's key = %v, want an UnauthorizedError", err)
	}
}

// The drive inside the Quark can hold the snapshot-backup role (#3999). An
// external drive's files are then copied onto it.
func TestSetRole_InternalDriveCanBeSnapshotBackup(t *testing.T) {
	queries := adminForRole(t)
	params := SetRoleParams{
		Ctx:     context.Background(),
		Queries: queries,
		Storage: probedStorage(t, storageutil.Device{
			Name:       "Built-in",
			MountPoint: t.TempDir(),
			IsInternal: true,
		}),
		Serial:   "",
		Role:     "snapshot-backup",
		Username: "admin",
		Password: dbtest.AuthKey("mypassword"),
		Health: func(storageutil.Device) *storageutil.DiskHealth {
			health := storageutil.DiskHealth{Verdict: storageutil.HealthHealthy, Reason: storageutil.ReasonHealthy}
			return &health
		},
	}
	result, err := SetRole(params)
	if err != nil {
		t.Fatalf("SetRole = %v", err)
	}
	if result.Serial != "" || result.Role != "snapshot-backup" {
		t.Fatalf("result = %+v", result)
	}
	role, err := queries.GetDeviceRole(context.Background(), "")
	if err != nil || role != "snapshot-backup" {
		t.Fatalf("role = %q, %v", role, err)
	}
}
