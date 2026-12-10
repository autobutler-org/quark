package placeutil

// cspell:ignore placeutil

import (
	"bytes"
	"compress/gzip"
	"math"
	"testing"
)

func TestNearestNamesTheCityAPhotoWasTakenIn(t *testing.T) {
	cases := []struct {
		name     string
		lat, lon float64
		want     string
	}{
		{"Notre-Dame, Paris", 48.8530, 2.3499, "Paris, France"},
		{"central Tokyo", 35.6595, 139.7005, "Tokyo, Japan"},
		{"Sydney Opera House", -33.8568, 151.2153, "Sydney, Australia"},
		{"Downtown Anchorage", 61.2176, -149.8997, "Anchorage, United States of America"},
		// Across the antimeridian: Suva sits at 178.4°E, the photo is still nearest it.
		{"Suva harbor", -18.1416, 178.4419, "Suva, Fiji"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			place, ok := Nearest(tc.lat, tc.lon)
			if !ok {
				t.Fatalf("Nearest(%v, %v) found no place", tc.lat, tc.lon)
			}
			if got := place.Label(); got != tc.want {
				t.Errorf("Nearest(%v, %v) = %q, want %q", tc.lat, tc.lon, got, tc.want)
			}
		})
	}
}

func TestNearestNamesNothingFarFromAnyPlace(t *testing.T) {
	cases := []struct {
		name     string
		lat, lon float64
	}{
		{"mid-Pacific", 0, -140},
		{"Southern Ocean", -60, -100},
		{"off the globe", 91, 0},
		{"NaN", math.NaN(), 0},
		{"infinite", 0, math.Inf(1)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if place, ok := Nearest(tc.lat, tc.lon); ok {
				t.Errorf("Nearest(%v, %v) = %q, want no place", tc.lat, tc.lon, place.Label())
			}
		})
	}
}

func TestEmbeddedTableLoads(t *testing.T) {
	places, err := table()
	if err != nil {
		t.Fatalf("table: %v", err)
	}
	// Natural Earth's 10m populated places hold about 7,300; a far smaller
	// count means the generator dropped rows.
	if len(places) < 7000 {
		t.Errorf("table holds %d places, want at least 7000", len(places))
	}
}

func TestParseRejectsAMalformedTable(t *testing.T) {
	for name, body := range map[string]string{
		"too few fields": "48.87\t2.33\tParis\n",
		"bad latitude":   "north\t2.33\tParis\tFrance\n",
		"off the globe":  "95\t2.33\tParis\tFrance\n",
	} {
		t.Run(name, func(t *testing.T) {
			var buf bytes.Buffer
			zw := gzip.NewWriter(&buf)
			_, _ = zw.Write([]byte(body))
			_ = zw.Close()
			if _, err := parse(buf.Bytes()); err == nil {
				t.Errorf("parse(%q) succeeded, want an error", body)
			}
		})
	}
	if _, err := parse([]byte("not gzip")); err == nil {
		t.Error("parse of non-gzip data succeeded, want an error")
	}
}

func TestDistanceKm(t *testing.T) {
	// Paris to London is about 344 km.
	if km := distanceKm(48.8566, 2.3522, 51.5074, -0.1278); math.Abs(km-344) > 2 {
		t.Errorf("distanceKm(Paris, London) = %.1f, want about 344", km)
	}
}

func BenchmarkNearest(b *testing.B) {
	for b.Loop() {
		Nearest(48.8530, 2.3499)
	}
}
