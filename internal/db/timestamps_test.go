package db_test

import (
	"context"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// TestSQLStampsMilliseconds checks that rows stamped by SQL keep
// millisecond-or-better UTC timestamps so two rows written within one second
// sort in write order (#3170).
func TestSQLStampsMilliseconds(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()

	stamps := make([]time.Time, 0, 2)
	for _, serial := range []string{"first", "second"} {
		if err := database.Queries.UpsertDeviceName(ctx, db.UpsertDeviceNameParams{DeviceSerial: serial, DisplayName: "disk"}); err != nil {
			t.Fatalf("UpsertDeviceName(%s): %v", serial, err)
		}
		var stamp time.Time
		if err := database.Db.QueryRow(`SELECT updated_at FROM device_names WHERE device_serial = $1`, serial).Scan(&stamp); err != nil {
			t.Fatalf("read %s: %v", serial, err)
		}
		if stamp.Location() != time.UTC {
			t.Errorf("%s stamped in %v, want UTC", serial, stamp.Location())
		}
		stamps = append(stamps, stamp)
		time.Sleep(2 * time.Millisecond)
	}
	if !stamps[0].Before(stamps[1]) {
		t.Errorf("first row stamped %v, not before the second's %v", stamps[0], stamps[1])
	}
}
