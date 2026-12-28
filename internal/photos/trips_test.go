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

// Home is Edinburgh; Lisbon is about 1,970 km away and Glasgow about 67 km.
var (
	tripHome   = usersettingsutil.TripHome{Lat: 55.9533, Lon: -3.1883, RadiusKm: usersettingsutil.DefaultTripRadiusKm}
	tripStart  = time.Date(2025, 6, 12, 9, 0, 0, 0, time.UTC)
	lisbon     = [2]float64{38.7223, -9.1393}
	glasgow    = [2]float64{55.8642, -4.2518}
	homeCorner = [2]float64{55.95, -3.19}
)

// tripPhotos makes n photos at pos, one every step from start, named
// prefix-0.jpg onwards.
func tripPhotos(prefix string, n int, start time.Time, step time.Duration, pos *[2]float64) []photos.TripPhoto {
	out := make([]photos.TripPhoto, n)
	for i := range out {
		out[i] = photos.TripPhoto{
			Key:     photos.DuplicatePhoto{RelPath: fmt.Sprintf("%s-%d.jpg", prefix, i)},
			TakenAt: start.Add(time.Duration(i) * step),
		}
		if pos != nil {
			out[i].Located, out[i].Lat, out[i].Lon = true, pos[0], pos[1]
		}
	}
	return out
}

// TestGroupTrips_SixDaysAbroad: 300 photos 1,970 km from home over six days
// form one trip, and the photos taken at home before and after are not on it
// (#4187).
func TestGroupTrips_SixDaysAbroad(t *testing.T) {
	t.Parallel()
	var all []photos.TripPhoto
	all = append(all, tripPhotos("before", 20, tripStart.Add(-72*time.Hour), time.Hour, &homeCorner)...)
	all = append(all, tripPhotos("trip", 300, tripStart, 6*24*time.Hour/300, &lisbon)...)
	all = append(all, tripPhotos("after", 20, tripStart.Add(7*24*time.Hour), time.Hour, &homeCorner)...)

	trips := photos.GroupTrips(all, tripHome)
	if len(trips) != 1 {
		t.Fatalf("trips = %d, want 1", len(trips))
	}
	trip := trips[0]
	if len(trip.Photos) != 300 || trip.ID != "2025-06-12" {
		t.Errorf("trip = %s with %d photos, want 2025-06-12 with 300", trip.ID, len(trip.Photos))
	}
	for _, p := range trip.Photos {
		if p.RelPath[:4] != "trip" {
			t.Errorf("%s is on the trip", p.RelPath)
		}
	}
	if trip.FarthestKm < 1900 || trip.FarthestKm > 2050 {
		t.Errorf("farthest = %.0f km, want about 1,970", trip.FarthestKm)
	}
}

// TestGroupTrips_EveningOutIsNotATrip: five photos one evening 67 km away are
// too few and too short to be a trip.
func TestGroupTrips_EveningOutIsNotATrip(t *testing.T) {
	t.Parallel()
	if trips := photos.GroupTrips(tripPhotos("out", 5, tripStart, 30*time.Minute, &glasgow), tripHome); len(trips) != 0 {
		t.Errorf("trips = %d, want none", len(trips))
	}
	// Plenty of photos, but all in one day: still not a trip.
	if trips := photos.GroupTrips(tripPhotos("day", 40, tripStart, 15*time.Minute, &glasgow), tripHome); len(trips) != 0 {
		t.Errorf("a day out with 40 photos: trips = %d, want none", len(trips))
	}
}

// TestGroupTrips_SplitsOnGapAndReturnHome: a gap of more than 48 hours, or a
// photo taken at home, ends a trip.
func TestGroupTrips_SplitsOnGapAndReturnHome(t *testing.T) {
	t.Parallel()
	var all []photos.TripPhoto
	all = append(all, tripPhotos("a", 12, tripStart, 3*time.Hour, &lisbon)...)
	// 3 days later, still away: a new trip.
	all = append(all, tripPhotos("b", 12, tripStart.Add(4*24*time.Hour), 3*time.Hour, &lisbon)...)
	// One photo at home, then away again within a day.
	all = append(all, tripPhotos("home", 1, tripStart.Add(6*24*time.Hour), 0, &homeCorner)...)
	all = append(all, tripPhotos("c", 12, tripStart.Add(6*24*time.Hour+time.Hour), 3*time.Hour, &glasgow)...)

	trips := photos.GroupTrips(all, tripHome)
	var ids []string
	for _, trip := range trips {
		ids = append(ids, fmt.Sprintf("%s:%d", trip.ID, len(trip.Photos)))
	}
	want := "[2025-06-18:12 2025-06-16:12 2025-06-12:12]"
	if fmt.Sprint(ids) != want {
		t.Errorf("trips = %v, want %v, newest first", ids, want)
	}
}

// TestGroupTrips_UnlocatedPhotosJoin: a photo with no position taken during
// a trip is on it; one taken before or after is not, and neither is one
// with no capture date.
func TestGroupTrips_UnlocatedPhotosJoin(t *testing.T) {
	t.Parallel()
	all := tripPhotos("trip", 12, tripStart, 3*time.Hour, &lisbon)
	all = append(all, tripPhotos("during", 1, tripStart.Add(5*time.Hour), 0, nil)...)
	all = append(all, tripPhotos("before", 1, tripStart.Add(-time.Hour), 0, nil)...)
	all = append(all, tripPhotos("after", 1, tripStart.Add(40*time.Hour), 0, nil)...)
	all = append(all, photos.TripPhoto{Key: photos.DuplicatePhoto{RelPath: "undated.jpg"}, Located: true, Lat: lisbon[0], Lon: lisbon[1]})

	trips := photos.GroupTrips(all, tripHome)
	if len(trips) != 1 || len(trips[0].Photos) != 13 {
		t.Fatalf("trips = %+v, want one of 13 photos", trips)
	}
	found := false
	for _, p := range trips[0].Photos {
		switch p.RelPath {
		case "during-0.jpg":
			found = true
		case "before-0.jpg", "after-0.jpg", "undated.jpg":
			t.Errorf("%s is on the trip", p.RelPath)
		}
	}
	if !found {
		t.Error("during-0.jpg is not on the trip")
	}
}

// TestSuggestHome is the mean of the busiest cell, and nothing without a
// position.
func TestSuggestHome(t *testing.T) {
	t.Parallel()
	all := tripPhotos("home", 30, tripStart, time.Hour, &homeCorner)
	all = append(all, tripPhotos("trip", 20, tripStart, time.Hour, &lisbon)...)
	home, ok := photos.SuggestHome(all)
	if !ok || home.Lat != 55.95 || home.Lon != -3.19 || home.RadiusKm != usersettingsutil.DefaultTripRadiusKm {
		t.Errorf("home = %+v, %v, want 55.95, -3.19", home, ok)
	}
	if _, ok := photos.SuggestHome(tripPhotos("none", 5, tripStart, time.Hour, nil)); ok {
		t.Error("a home was suggested with no positions")
	}
}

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
	h.getJSON(t, "/api/v1/photos/trips", &got)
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
	h.getJSON(t, "/api/v1/photos/trips", &got)
	if got.SuggestedHome != nil || len(got.Trips) != 1 {
		t.Fatalf("trips = %+v, want one", got)
	}
	trip := got.Trips[0]
	if trip.ID != "2025-06-12" || trip.Count != 12 || trip.Name != "Lisbon" || !trip.Hidden ||
		trip.Place == "" || trip.Cover.RelPath == "" || len(trip.Photos) != 0 {
		t.Errorf("trip = %+v, want 2025-06-12, 12 photos, named and hidden, no photo list", trip)
	}

	var one photos.Trip
	h.getJSON(t, "/api/v1/photos/trips/2025-06-12", &one)
	if len(one.Photos) != 12 || one.Photos[0].RelPath != "shared/trip/00.jpg" {
		t.Errorf("trip photos = %d, first %+v, want 12 oldest first", len(one.Photos), one.Photos)
	}
	for _, p := range one.Photos {
		if p.RelPath == "private/during.jpg" {
			t.Error("bob's trip holds a photo bob cannot read")
		}
	}
	if w := h.do(http.MethodGet, "/api/v1/photos/trips/2025-06-13", ""); w.Code != http.StatusNotFound {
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
	h.getJSON(t, "/api/v1/photos/trips", &got)
	if got.Enabled || len(got.Trips) != 0 || got.SuggestedHome != nil {
		t.Errorf("off = %+v, want disabled and empty", got)
	}
	if w := h.do(http.MethodGet, "/api/v1/photos/trips/2025-06-12", ""); w.Code != http.StatusNotFound {
		t.Errorf("trip while off = %d, want 404", w.Code)
	}
}
