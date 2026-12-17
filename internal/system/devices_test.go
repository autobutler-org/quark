package system_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/system"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/gin-gonic/gin"
)

func newDevicesEngine(t *testing.T) (*gin.Engine, db.Querier) {
	t.Helper()
	database := dbtest.NewDB(t)
	deps := system.DevicesDeps{Database: database}
	// routes.go mounts NewDevicesAdminRouter behind RequireAdmin.
	engine := testkit.NewTestEngine(
		testkit.WithRouter(system.NewDevicesRouter(deps), system.NewDevicesAdminRouter(deps)),
	)
	return engine, database.Queries
}

// TestListDevices_Empty verifies GET /devices returns an empty array when no
// devices have been recorded.
func TestListDevices_Empty(t *testing.T) {
	engine, _ := newDevicesEngine(t)

	w := testkit.DoGet(engine, "/api/v0/devices")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /devices returned %d: %s", w.Code, w.Body.String())
	}
	var devices []system.ConnectedDeviceJSON
	json.Unmarshal(w.Body.Bytes(), &devices)
	if devices == nil {
		t.Error("expected empty slice, not null")
	}
	if len(devices) != 0 {
		t.Errorf("expected 0 devices, got %d", len(devices))
	}
}

// TestListDevices_ReturnsUpsertedDevices verifies that devices upserted into
// the DB appear in GET /devices.
func TestListDevices_ReturnsUpsertedDevices(t *testing.T) {
	engine, queries := newDevicesEngine(t)
	ctx := context.Background()

	_, err := queries.UpsertConnectedDevice(ctx, db.UpsertConnectedDeviceParams{
		IpAddress: "192.168.1.10",
		UserAgent: "Quark-Flutter/1.0",
	})
	if err != nil {
		t.Fatalf("UpsertConnectedDevice: %v", err)
	}

	w := testkit.DoGet(engine, "/api/v0/devices")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /devices returned %d: %s", w.Code, w.Body.String())
	}
	var devices []system.ConnectedDeviceJSON
	json.Unmarshal(w.Body.Bytes(), &devices)
	if len(devices) != 1 {
		t.Fatalf("expected 1 device, got %d; body: %s", len(devices), w.Body.String())
	}
	if devices[0].IPAddress != "192.168.1.10" {
		t.Errorf("IPAddress = %q; want '192.168.1.10'", devices[0].IPAddress)
	}
	if devices[0].UserAgent != "Quark-Flutter/1.0" {
		t.Errorf("UserAgent = %q; want 'Quark-Flutter/1.0'", devices[0].UserAgent)
	}
}

// TestDeleteDevice_RemovesEntry verifies DELETE /devices/:id removes the
// device so it no longer appears in the listing.
func TestDeleteDevice_RemovesEntry(t *testing.T) {
	engine, queries := newDevicesEngine(t)
	ctx := context.Background()

	device, err := queries.UpsertConnectedDevice(ctx, db.UpsertConnectedDeviceParams{
		IpAddress: "10.0.0.5",
		UserAgent: "test-agent",
	})
	if err != nil {
		t.Fatalf("UpsertConnectedDevice: %v", err)
	}

	w := testkit.DoRequest(engine, http.MethodDelete, fmt.Sprintf("/api/v0/devices/%d", device.ID), nil, "")
	if w.Code != http.StatusOK {
		t.Fatalf("DELETE returned %d: %s", w.Code, w.Body.String())
	}

	// Verify gone from listing.
	w2 := testkit.DoGet(engine, "/api/v0/devices")
	var devices []system.ConnectedDeviceJSON
	json.Unmarshal(w2.Body.Bytes(), &devices)
	if len(devices) != 0 {
		t.Errorf("expected 0 devices after delete, got %d", len(devices))
	}
}

// TestDeleteDevice_InvalidID verifies DELETE /devices/:id returns 400 for a
// non-integer ID.
func TestDeleteDevice_InvalidID(t *testing.T) {
	engine, _ := newDevicesEngine(t)

	w := testkit.DoRequest(engine, http.MethodDelete, "/api/v0/devices/not-a-number", nil, "")
	if w.Code != http.StatusBadRequest {
		t.Errorf("expected 400, got %d: %s", w.Code, w.Body.String())
	}
}

// TestListDevices_RequestCountIncrementsOnUpsert verifies that re-upserting
// the same IP+agent increments the request count.
func TestListDevices_RequestCountIncrementsOnUpsert(t *testing.T) {
	engine, queries := newDevicesEngine(t)
	ctx := context.Background()

	params := db.UpsertConnectedDeviceParams{
		IpAddress: "172.16.0.1",
		UserAgent: "curl/7.88",
	}
	queries.UpsertConnectedDevice(ctx, params)
	queries.UpsertConnectedDevice(ctx, params)
	queries.UpsertConnectedDevice(ctx, params)

	w := testkit.DoGet(engine, "/api/v0/devices")
	var devices []system.ConnectedDeviceJSON
	json.Unmarshal(w.Body.Bytes(), &devices)
	if len(devices) != 1 {
		t.Fatalf("expected 1 device, got %d", len(devices))
	}
	if devices[0].RequestCount < 3 {
		t.Errorf("RequestCount = %d; want >= 3", devices[0].RequestCount)
	}
}

// TestListDevices_MarksCallersRowCurrent verifies GET /devices sets current
// on the row whose IP address and User-Agent match the request, and on no
// other: the same browser seen from another address is a different row.
func TestListDevices_MarksCallersRowCurrent(t *testing.T) {
	engine, queries := newDevicesEngine(t)
	ctx := context.Background()

	const userAgent = "Mozilla/5.0 (this browser)"
	req := httptest.NewRequest(http.MethodGet, "/api/v0/devices", nil)
	req.Header.Set("User-Agent", userAgent)
	// httptest.NewRequest's RemoteAddr, which is what gin's ClientIP reports
	// when no proxy header is set.
	const callerIP = "192.0.2.1"

	for _, ip := range []string{callerIP, "192.0.2.99"} {
		if _, err := queries.UpsertConnectedDevice(ctx, db.UpsertConnectedDeviceParams{
			IpAddress: ip,
			UserAgent: userAgent,
		}); err != nil {
			t.Fatalf("UpsertConnectedDevice(%s): %v", ip, err)
		}
	}

	w := httptest.NewRecorder()
	engine.ServeHTTP(w, req)
	if w.Code != http.StatusOK {
		t.Fatalf("GET /devices returned %d: %s", w.Code, w.Body.String())
	}
	var devices []system.ConnectedDeviceJSON
	if err := json.Unmarshal(w.Body.Bytes(), &devices); err != nil {
		t.Fatalf("decode: %v; body: %s", err, w.Body.String())
	}
	if len(devices) != 2 {
		t.Fatalf("expected 2 devices, got %d; body: %s", len(devices), w.Body.String())
	}
	for _, d := range devices {
		if want := d.IPAddress == callerIP; d.Current != want {
			t.Errorf("device %s: Current = %v; want %v", d.IPAddress, d.Current, want)
		}
	}
}

// TestListDevices_DistinctIPAndUA verifies that two rows are kept whenever
// either the IP address or the User-Agent differs.
func TestListDevices_DistinctIPAndUA(t *testing.T) {
	cases := []struct {
		name  string
		first [2]string
		other [2]string
	}{
		{"same IP different UA", [2]string{"10.0.0.2", "Chrome/100"}, [2]string{"10.0.0.2", "Firefox/99"}},
		{"same UA different IP", [2]string{"192.168.0.1", "curl/7.0"}, [2]string{"192.168.0.2", "curl/7.0"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			engine, queries := newDevicesEngine(t)
			ctx := context.Background()
			for _, pair := range [][2]string{tc.first, tc.other} {
				if _, err := queries.UpsertConnectedDevice(ctx, db.UpsertConnectedDeviceParams{
					IpAddress: pair[0],
					UserAgent: pair[1],
				}); err != nil {
					t.Fatalf("UpsertConnectedDevice(%v): %v", pair, err)
				}
			}
			w := testkit.DoGet(engine, "/api/v0/devices")
			if w.Code != http.StatusOK {
				t.Fatalf("GET /devices = %d: %s", w.Code, w.Body.String())
			}
			var devices []system.ConnectedDeviceJSON
			if err := json.Unmarshal(w.Body.Bytes(), &devices); err != nil {
				t.Fatalf("decode: %v", err)
			}
			if len(devices) != 2 {
				t.Errorf("expected 2 distinct devices, got %d", len(devices))
			}
		})
	}
}
