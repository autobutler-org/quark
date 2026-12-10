package placeutil

// cspell:ignore placeutil

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"fmt"
	"math"
	"strconv"
	"strings"
)

// table is the embedded place table, parsed on first use.
func table() ([]Place, error) {
	loaded.once.Do(func() {
		loaded.places, loaded.err = parse(placesGz)
	})
	return loaded.places, loaded.err
}

// parse reads a gzip-compressed place table. Its size is fixed at build time,
// not by a user, so it is read whole.
func parse(gz []byte) ([]Place, error) {
	zr, err := gzip.NewReader(bytes.NewReader(gz))
	if err != nil {
		return nil, fmt.Errorf("open place table: %w", err)
	}
	defer func() { _ = zr.Close() }()
	var places []Place
	scanner := bufio.NewScanner(zr)
	for line := 1; scanner.Scan(); line++ {
		fields := strings.Split(scanner.Text(), "\t")
		if len(fields) != 4 {
			return nil, fmt.Errorf("place table line %d: %d fields, want 4", line, len(fields))
		}
		lat, latErr := strconv.ParseFloat(fields[0], 64)
		lon, lonErr := strconv.ParseFloat(fields[1], 64)
		if latErr != nil || lonErr != nil || !onGlobe(lat, lon) {
			return nil, fmt.Errorf("place table line %d: bad position %q, %q", line, fields[0], fields[1])
		}
		places = append(places, Place{Name: fields[2], Country: fields[3], Latitude: lat, Longitude: lon})
	}
	if err := scanner.Err(); err != nil {
		return nil, fmt.Errorf("read place table: %w", err)
	}
	return places, nil
}

// onGlobe is whether lat, lon is a finite position within ±90 and ±180.
func onGlobe(lat, lon float64) bool {
	return lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180
}

// distanceKm is the great-circle distance between two positions, by the
// haversine formula.
func distanceKm(lat1, lon1, lat2, lon2 float64) float64 {
	rad := math.Pi / 180
	dLat := (lat2 - lat1) * rad
	dLon := (lon2 - lon1) * rad
	a := math.Sin(dLat/2)*math.Sin(dLat/2) +
		math.Cos(lat1*rad)*math.Cos(lat2*rad)*math.Sin(dLon/2)*math.Sin(dLon/2)
	return 2 * earthRadiusKm * math.Asin(math.Min(1, math.Sqrt(a)))
}
