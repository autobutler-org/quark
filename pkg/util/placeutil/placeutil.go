// Package placeutil names a GPS position without a network call (#4334).
//
// A photo's coordinates never leave the Quark: the names come from a table
// embedded in the binary, Natural Earth's 10m populated places (public
// domain), about 7,300 cities and towns in an 89 KB gzip file that
// scripts/generate-places.bash builds. Resolution is the nearest of those
// places, so a photo taken in a village reads as the town it is near.
package placeutil

// cspell:ignore placeutil

import "math"

// Place is a city or town from the embedded table.
type Place struct {
	// Name is the place's own name, such as "Paris".
	Name string
	// Country is the name of the country it is in, such as "France".
	Country string
	// Latitude and Longitude are where the place is, to two decimals.
	Latitude  float64
	Longitude float64
}

// Label is how a person reads the place: "Paris, France".
func (p Place) Label() string {
	return p.Name + ", " + p.Country
}

// Nearest is the place in the table closest to lat, lon, by great-circle
// distance. ok is false when none lies within maxDistanceKm (out at sea, in
// a wilderness far from any town), when the position is not on the globe,
// and when the table cannot be read.
func Nearest(lat, lon float64) (place Place, ok bool) {
	if !onGlobe(lat, lon) {
		return Place{}, false
	}
	places, err := table()
	if err != nil {
		return Place{}, false
	}
	best, bestKm := -1, maxDistanceKm
	for i, p := range places {
		// A degree of latitude is never shorter than kmPerDegree, so a place
		// further north or south than that band cannot be close enough, and
		// the trigonometry is skipped for nearly the whole table.
		if math.Abs(p.Latitude-lat)*kmPerDegree > maxDistanceKm {
			continue
		}
		if km := distanceKm(lat, lon, p.Latitude, p.Longitude); km <= bestKm {
			best, bestKm = i, km
		}
	}
	if best < 0 {
		return Place{}, false
	}
	return places[best], true
}
