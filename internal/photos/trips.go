package photos

import (
	"fmt"
	"math"
	"sort"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// The rules a run of photos away from home must meet to be a trip (#4187).
// They are defaults to tune, not settled values.
const (
	// TripMaxGap is the longest time between two photos taken away from home
	// that still keeps them on one trip.
	TripMaxGap = 48 * time.Hour
	// TripMinPhotos is the fewest photos with a position away from home a
	// trip has, so a lunch out is not a trip.
	TripMinPhotos = 10
	// TripMinSpan is the shortest time from a trip's first photo to its last.
	TripMinSpan = 24 * time.Hour
)

// tripHomeCellDegrees is the size of the grid cells a home suggestion counts
// photos in: about 11 km of latitude.
const tripHomeCellDegrees = 0.1

// TripPhoto is one photo as trip grouping sees it.
type TripPhoto struct {
	// Key names the photo.
	Key DuplicatePhoto
	// TakenAt is the EXIF capture date. A photo without one is never on a
	// trip: there is no telling when it was taken.
	TakenAt time.Time
	// Located is whether Lat and Lon hold the photo's GPS position.
	Located  bool
	Lat, Lon float64
}

// GroupedTrip is one run of photos [GroupTrips] found.
type GroupedTrip struct {
	// ID is the day the trip started, as [usersettingsutil.TripIDLayout]
	// spells it. Two trips never start on the same day: each one spans at
	// least [TripMinSpan].
	ID string
	// Start and End are the first and last capture dates on the trip.
	Start, End time.Time
	// Photos are every photo on the trip, oldest first: the ones taken away
	// from home and the ones without a position taken in between.
	Photos []DuplicatePhoto
	// Cover is the middle photo taken away from home, and CoverLat, CoverLon
	// its position.
	Cover              DuplicatePhoto
	CoverLat, CoverLon float64
	// FarthestKm is how far from home the trip went.
	FarthestKm float64
}

// GroupTrips finds the trips in photos, newest first (#4187). Only capture
// times and positions decide, and every photo is placed by its own GPS:
//
//   - a photo is away when it was taken further than home.RadiusKm from home;
//   - away photos, oldest first, make one run until a photo taken at home or
//     a gap longer than [TripMaxGap];
//   - a run is a trip when it holds at least [TripMinPhotos] away photos and
//     spans at least [TripMinSpan];
//   - a photo with no position taken between a trip's first and last away
//     photos is on the trip too.
func GroupTrips(photos []TripPhoto, home usersettingsutil.TripHome) []GroupedTrip {
	dated := make([]TripPhoto, 0, len(photos))
	for _, p := range photos {
		if !p.TakenAt.IsZero() {
			dated = append(dated, p)
		}
	}
	sort.Slice(dated, func(i, j int) bool {
		a, b := dated[i], dated[j]
		if !a.TakenAt.Equal(b.TakenAt) {
			return a.TakenAt.Before(b.TakenAt)
		}
		if a.Key.DeviceSerial != b.Key.DeviceSerial {
			return a.Key.DeviceSerial < b.Key.DeviceSerial
		}
		return a.Key.RelPath < b.Key.RelPath
	})

	var trips []GroupedTrip
	// run holds the indexes into dated of the current run's away photos.
	var run []int
	flush := func() {
		defer func() { run = nil }()
		if len(run) < TripMinPhotos {
			return
		}
		first, last := dated[run[0]], dated[run[len(run)-1]]
		if last.TakenAt.Sub(first.TakenAt) < TripMinSpan {
			return
		}
		cover := dated[run[len(run)/2]]
		trip := GroupedTrip{
			ID:    first.TakenAt.UTC().Format(usersettingsutil.TripIDLayout),
			Start: first.TakenAt, End: last.TakenAt,
			Cover: cover.Key, CoverLat: cover.Lat, CoverLon: cover.Lon,
		}
		// Every located photo between the ends is away, or it would have
		// ended the run, so the trip is everything from one end to the other.
		for _, p := range dated[run[0] : run[len(run)-1]+1] {
			trip.Photos = append(trip.Photos, p.Key)
			if p.Located {
				trip.FarthestKm = math.Max(trip.FarthestKm, distanceKm(home.Lat, home.Lon, p.Lat, p.Lon))
			}
		}
		trips = append(trips, trip)
	}
	for i, p := range dated {
		if !p.Located {
			continue
		}
		if distanceKm(home.Lat, home.Lon, p.Lat, p.Lon) <= home.RadiusKm {
			flush()
			continue
		}
		if len(run) > 0 && p.TakenAt.Sub(dated[run[len(run)-1]].TakenAt) > TripMaxGap {
			flush()
		}
		run = append(run, i)
	}
	flush()

	for i, j := 0, len(trips)-1; i < j; i, j = i+1, j-1 {
		trips[i], trips[j] = trips[j], trips[i]
	}
	return trips
}

// SuggestHome is where most of photos were taken, offered as an account's
// home until it sets one (#4187): the mean position of the photos in the
// busiest cell of a [tripHomeCellDegrees] grid, with
// [usersettingsutil.DefaultTripRadiusKm]. ok is false when no photo has a
// position.
func SuggestHome(photos []TripPhoto) (home usersettingsutil.TripHome, ok bool) {
	type cell struct{ lat, lon int }
	type tally struct {
		n          int
		sumLat     float64
		sumLon     float64
		firstIndex int
	}
	cells := map[cell]*tally{}
	var best *tally
	for i, p := range photos {
		if !p.Located {
			continue
		}
		c := cell{int(math.Floor(p.Lat / tripHomeCellDegrees)), int(math.Floor(p.Lon / tripHomeCellDegrees))}
		t := cells[c]
		if t == nil {
			t = &tally{firstIndex: i}
			cells[c] = t
		}
		t.n++
		t.sumLat += p.Lat
		t.sumLon += p.Lon
		// Ties go to the cell seen first, so the answer does not depend on
		// map order.
		if best == nil || t.n > best.n || (t.n == best.n && t.firstIndex < best.firstIndex) {
			best = t
		}
	}
	if best == nil {
		return usersettingsutil.TripHome{}, false
	}
	return usersettingsutil.TripHome{
		Lat:      RoundTo(best.sumLat/float64(best.n), 4),
		Lon:      RoundTo(best.sumLon/float64(best.n), 4),
		RadiusKm: usersettingsutil.DefaultTripRadiusKm,
	}, true
}

// TripsParams names the library whose trips to find and the account they
// are found for.
type TripsParams struct {
	// List is the library listing, Access included: only what it lists can
	// be on a trip. Offset, Limit, Sort, Query, IncludeVideos and Stacks are
	// ignored.
	List ListPhotosParams
	// Enabled is whether the account lets Photos use where its photos were
	// taken (the photo map setting, #4277). Off finds nothing.
	Enabled bool
	// Settings holds the account's home and trip overrides.
	Settings usersettingsutil.Settings
	// PhotosOf is the id of the trip whose Photos to fill in, empty for
	// none.
	PhotosOf string
}

// TripPhotoRef names a photo on a trip.
type TripPhotoRef struct {
	Serial  string `json:"serial"`
	RelPath string `json:"relPath"`
}

// Trip is one trip as the API reports it.
type Trip struct {
	// ID is the day the trip started, YYYY-MM-DD, and how an override names
	// it.
	ID string `json:"id"`
	// Name is what the account called the trip, empty for no name.
	Name string `json:"name,omitempty"`
	// Place is the nearest town to the cover photo, from the Quark's own
	// place table, empty when none is near. No third party is asked.
	Place string `json:"place,omitempty"`
	// Start and End are the first and last capture dates, in Unix seconds.
	Start int64 `json:"start"`
	End   int64 `json:"end"`
	// Count is how many photos are on the trip.
	Count int `json:"count"`
	// Cover is the photo that stands for the trip.
	Cover TripPhotoRef `json:"cover"`
	// FarthestKm is how far from home the trip went, to the kilometer.
	FarthestKm int `json:"farthestKm"`
	// Hidden marks a trip the account hid.
	Hidden bool `json:"hidden,omitempty"`
	// Photos are the trip's photos, oldest first. Only GET
	// /photos/trips/{id} fills them in.
	Photos []PhotoSummary `json:"photos,omitempty"`
}

// TripsResult is an account's trips, and the home they are measured from.
type TripsResult struct {
	// Enabled is false when the account turned off its photo map, and so
	// where its photos were taken: it has no trips and the app shows none.
	Enabled bool `json:"enabled"`
	// Home is the account's home, null until it sets one.
	Home *usersettingsutil.TripHome `json:"home"`
	// SuggestedHome is where most of the account's photos were taken, for
	// it to confirm as its home. Null when Home is set or no photo has a
	// position.
	SuggestedHome *usersettingsutil.TripHome `json:"suggestedHome"`
	// HomePlace is the nearest town to Home, or else to SuggestedHome, from
	// the Quark's own place table, empty when none is near.
	HomePlace string `json:"homePlace,omitempty"`
	// Trips are the account's trips, newest first, hidden ones included and
	// marked.
	Trips []Trip `json:"trips"`
}

// Trips finds the trips in the caller's library (#4187). It is a view of
// the library, computed afresh on every call from the capture dates and
// positions the index stored, so a photo added is on its trip the next time
// it is asked for. Nothing moves and no album changes.
func Trips(params TripsParams) (TripsResult, error) {
	result := TripsResult{Enabled: params.Enabled, Trips: []Trip{}}
	if !params.Enabled {
		return result, nil
	}
	photos, readable, err := tripPhotos(params.List)
	if err != nil {
		return TripsResult{}, err
	}
	home := params.Settings.TripHome
	if home == nil {
		if suggested, ok := SuggestHome(photos); ok {
			result.SuggestedHome = &suggested
			result.HomePlace = placeLabel(suggested.Lat, suggested.Lon)
		}
		return result, nil
	}
	result.Home = home
	result.HomePlace = placeLabel(home.Lat, home.Lon)
	for _, grouped := range GroupTrips(photos, *home) {
		override := params.Settings.TripOverrides[grouped.ID]
		trip := Trip{
			ID: grouped.ID, Name: override.Name, Hidden: override.Hidden,
			Place: placeLabel(grouped.CoverLat, grouped.CoverLon),
			Start: grouped.Start.Unix(), End: grouped.End.Unix(),
			Count:      len(grouped.Photos),
			Cover:      tripRef(readable[grouped.Cover]),
			FarthestKm: int(math.Round(grouped.FarthestKm)),
		}
		if grouped.ID == params.PhotosOf {
			for _, key := range grouped.Photos {
				trip.Photos = append(trip.Photos, readable[key])
			}
		}
		result.Trips = append(result.Trips, trip)
	}
	return result, nil
}

// placeLabel is the nearest town to lat, lon, or empty when none is near.
func placeLabel(lat, lon float64) string {
	if place, ok := Nearest(lat, lon); ok {
		return place.Label()
	}
	return ""
}

// tripRef is the API's name for photo.
func tripRef(photo PhotoSummary) TripPhotoRef {
	return TripPhotoRef{Serial: photo.Serial, RelPath: photo.RelPath}
}

// tripPhotos is every photo the listing reads, with the capture date and the
// position the index stored for each, and the listing's entry for each.
func tripPhotos(list ListPhotosParams) ([]TripPhoto, map[DuplicatePhoto]PhotoSummary, error) {
	list.Offset, list.Limit, list.Sort, list.Query = 0, math.MaxInt, SortAdded, ""
	list.IncludeVideos, list.Stacks = false, false
	library, err := ListPhotos(list)
	if err != nil {
		return nil, nil, fmt.Errorf("list photos: %w", err)
	}
	readable := make(map[DuplicatePhoto]PhotoSummary, len(library.Photos))
	for _, photo := range library.Photos {
		key := DuplicatePhoto{DeviceSerial: photo.Serial, RelPath: accessutil.Canonical(photo.RelPath)}
		if !storageutil.IsTrashPath(key.RelPath) {
			readable[key] = photo
		}
	}
	if list.Queries == nil {
		return nil, readable, nil
	}
	dates, err := list.Queries.ListPhotoTakenAt(list.Ctx)
	if err != nil {
		return nil, nil, fmt.Errorf("list photo dates: %w", err)
	}
	locations, err := list.Queries.ListPhotoLocations(list.Ctx)
	if err != nil {
		return nil, nil, fmt.Errorf("list photo locations: %w", err)
	}
	// at is each readable photo's index in photos.
	at := make(map[DuplicatePhoto]int, len(dates))
	var photos []TripPhoto
	entry := func(key DuplicatePhoto) *TripPhoto {
		if _, ok := readable[key]; !ok {
			return nil
		}
		i, ok := at[key]
		if !ok {
			i = len(photos)
			at[key] = i
			photos = append(photos, TripPhoto{Key: key})
		}
		return &photos[i]
	}
	for _, row := range dates {
		if p := entry(DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}); p != nil && row.TakenAt.Valid {
			p.TakenAt = row.TakenAt.Time
		}
	}
	for _, row := range locations {
		// The same rule the map places a photo by: a 0,0 or malformed
		// position is no position.
		lat, lon, ok := ValidPosition(&ExifData{
			HasGPS: true, Latitude: row.Latitude.Float64, Longitude: row.Longitude.Float64,
		})
		if !ok {
			continue
		}
		if p := entry(DuplicatePhoto{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}); p != nil {
			p.Located, p.Lat, p.Lon = true, lat, lon
		}
	}
	return photos, readable, nil
}
