package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// tripHarness is a photo harness acting as bob, who can read shared/, with
// twelve photos taken in Lisbon over two days in shared/trip and one in
// private/ that bob cannot read, taken during the trip.
func tripHarness(t *testing.T) photoHarness {
	t.Helper()
	h := newPhotoHarness(t)
	*h.principal = accessutil.Principal{UserID: h.userID}
	h.grant(t, "shared", accessutil.Read)
	ctx := context.Background()
	upsert := func(rel string, at time.Time, pos *[2]float64) {
		h.writeJPEG(t, rel)
		params := db.UpsertPhotoHashParams{
			RelPath: rel, TakenChecked: true, TakenAt: sql.NullTime{Time: at, Valid: true},
		}
		if pos != nil {
			params.Latitude = sql.NullFloat64{Float64: pos[0], Valid: true}
			params.Longitude = sql.NullFloat64{Float64: pos[1], Valid: true}
		}
		if err := h.database.Queries.UpsertPhotoHash(ctx, params); err != nil {
			t.Fatal(err)
		}
	}
	for i := range 12 {
		upsert(fmt.Sprintf("shared/trip/%02d.jpg", i), tripStart.Add(time.Duration(i)*3*time.Hour), &lisbon)
	}
	upsert("shared/home.jpg", tripStart.Add(-48*time.Hour), &homeCorner)
	upsert("shared/home2.jpg", tripStart.Add(-50*time.Hour), &homeCorner)
	upsert("private/during.jpg", tripStart.Add(4*time.Hour), nil)
	return h
}

// saveSettings stores bob's settings.
func (h photoHarness) saveSettings(t *testing.T, s usersettingsutil.Settings) {
	t.Helper()
	if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
		Queries: h.database.Queries, UserID: h.userID, Settings: s,
	}); err != nil {
		t.Fatal(err)
	}
}

// getJSON GETs path and decodes the 200 answer into out.
func (h photoHarness) getJSON(t *testing.T, path string, out any) {
	t.Helper()
	w := h.do(http.MethodGet, path, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET %s = %d %s", path, w.Code, w.Body.String())
	}
	if err := json.Unmarshal(w.Body.Bytes(), out); err != nil {
		t.Fatal(err)
	}
}

// TestTrips_SuggestsHomeThenGroups: with no home set, the Quark suggests one
// and lists no trips; with one set, the Lisbon run is a trip of bob's photos
// only, named and hidden as bob's overrides say (#4187).
func TestTrips_SuggestsHomeThenGroups(t *testing.T) {
	h := tripHarness(t)

	var got photos.TripsResult
	h.getJSON(t, "/api/v0/photos/trips", &got)
	if !got.Enabled || got.Home != nil || got.SuggestedHome == nil || len(got.Trips) != 0 {
		t.Fatalf("no home = %+v, want a suggestion and no trips", got)
	}
	// The twelve Lisbon photos outnumber the two at home.
	if got.SuggestedHome.Lat != lisbon[0] || got.HomePlace == "" {
		t.Errorf("suggested = %+v, want the busiest place", got.SuggestedHome)
	}

	home := tripHome
	h.saveSettings(t, usersettingsutil.Settings{
		TripHome:      &home,
		TripOverrides: map[string]usersettingsutil.TripOverride{"2025-06-12": {Name: "Lisbon", Hidden: true}},
	})
	h.getJSON(t, "/api/v0/photos/trips", &got)
	if got.SuggestedHome != nil || len(got.Trips) != 1 {
		t.Fatalf("trips = %+v, want one", got)
	}
	trip := got.Trips[0]
	if trip.ID != "2025-06-12" || trip.Count != 12 || trip.Name != "Lisbon" || !trip.Hidden ||
		trip.Place == "" || trip.Cover.RelPath == "" || len(trip.Photos) != 0 {
		t.Errorf("trip = %+v, want 2025-06-12, 12 photos, named and hidden, no photo list", trip)
	}

	var one photos.Trip
	h.getJSON(t, "/api/v0/photos/trips/2025-06-12", &one)
	if len(one.Photos) != 12 || one.Photos[0].RelPath != "shared/trip/00.jpg" {
		t.Errorf("trip photos = %d, first %+v, want 12 oldest first", len(one.Photos), one.Photos)
	}
	for _, p := range one.Photos {
		if p.RelPath == "private/during.jpg" {
			t.Error("bob's trip holds a photo bob cannot read")
		}
	}
	if w := h.do(http.MethodGet, "/api/v0/photos/trips/2025-06-13", ""); w.Code != http.StatusNotFound {
		t.Errorf("unknown trip = %d, want 404", w.Code)
	}
}

// TestTrips_OffWithPhotoMap: an account whose photo map is off has no trips,
// even with a home set.
func TestTrips_OffWithPhotoMap(t *testing.T) {
	h := tripHarness(t)
	off, home := false, tripHome
	h.saveSettings(t, usersettingsutil.Settings{PhotoMapEnabled: &off, TripHome: &home})

	var got photos.TripsResult
	h.getJSON(t, "/api/v0/photos/trips", &got)
	if got.Enabled || len(got.Trips) != 0 || got.SuggestedHome != nil {
		t.Errorf("off = %+v, want disabled and empty", got)
	}
	if w := h.do(http.MethodGet, "/api/v0/photos/trips/2025-06-12", ""); w.Code != http.StatusNotFound {
		t.Errorf("trip while off = %d, want 404", w.Code)
	}
}
