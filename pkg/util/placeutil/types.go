package placeutil

// cspell:ignore placeutil

import (
	_ "embed"
	"math"
	"sync"
)

// maxDistanceKm is how far a photo can be from the nearest place in the table
// and still be named after it. Past it the name would mislead more than help,
// and the viewer shows coordinates instead.
const maxDistanceKm = 100.0

// earthRadiusKm is the mean radius of the Earth.
const earthRadiusKm = 6371.0

// kmPerDegree is the length of one degree of latitude on that sphere.
const kmPerDegree = earthRadiusKm * math.Pi / 180

// placesGz is the place table: one place per line, latitude, longitude, name
// and country separated by tabs, gzip-compressed.
//
//go:embed places.tsv.gz
var placesGz []byte

// loaded holds the parsed table, read once on the first lookup and kept:
// about 7,300 small structs.
var loaded struct {
	once   sync.Once
	places []Place
	err    error
}
