package photos

// cspell:ignore placeutil

import (
	"bytes"
	"compress/gzip"
	"math"
	"testing"
)

func TestNearestNamesTheCityAPhotoWasTakenIn(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name     string
		lat, lon float64
		want     string
	}{
		{"Notre-Dame, Paris", 48.8530, 2.3499, "Paris, France"},
		{"central Tokyo", 35.6595, 139.7005, "Tokyo, Japan"},
		{"Sydney Opera House", -33.8568, 151.2153, "Sydney, New South Wales, Australia"},
		{"Downtown Anchorage", 61.2176, -149.8997, "Anchorage, Alaska, United States of America"},
		{"Portland, Oregon", 45.5152, -122.6784, "Portland, Oregon, United States of America"},
		{"Portland, Maine", 43.6591, -70.2568, "Portland, Maine, United States of America"},
		{"Vancouver, British Columbia", 49.2827, -123.1207, "Vancouver, British Columbia, Canada"},
		{"Vancouver, Washington", 45.6387, -122.6615, "Vancouver, Washington, United States of America"},
		{"the National Mall", 38.8895, -77.0230, "Washington, D.C., United States of America"},
		// The table holds a region for London, but only a borough's.
		{"Westminster", 51.5007, -0.1246, "London, United Kingdom"},
		{"Singapore", 1.2868, 103.8545, "Singapore, Singapore"},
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

func TestLabelNamesTheRegionOnlyWherePeopleDo(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name  string
		place Place
		want  string
	}{
		{"a country on the list", Place{Name: "Toronto", Region: "Ontario", Country: "Canada"}, "Toronto, Ontario, Canada"},
		{"a country on the list, no region", Place{Name: "Toronto", Country: "Canada"}, "Toronto, Canada"},
		{"a country off the list", Place{Name: "Munich", Region: "Bayern", Country: "Germany"}, "Munich, Germany"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := tc.place.Label(); got != tc.want {
				t.Errorf("Label() = %q, want %q", got, tc.want)
			}
		})
	}
}

func TestEveryPlaceInACountryNamedByRegionHasOne(t *testing.T) {
	t.Parallel()
	places, err := table()
	if err != nil {
		t.Fatalf("table: %v", err)
	}
	found := map[string]int{}
	for _, p := range places {
		if !regionCountries[p.Country] {
			continue
		}
		found[p.Country]++
		if p.Region == "" && p.Name != "Washington, D.C." {
			t.Errorf("%s, %s has no region", p.Name, p.Country)
		}
	}
	for country := range regionCountries {
		if found[country] == 0 {
			t.Errorf("no place in the table is in %q", country)
		}
	}
}

func TestNearestNamesNothingFarFromAnyPlace(t *testing.T) {
	t.Parallel()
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
	t.Parallel()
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
	t.Parallel()
	for name, body := range map[string]string{
		"too few fields": "48.87\t2.33\tParis\tFrance\n",
		"bad latitude":   "north\t2.33\tParis\tÎle-de-France\tFrance\n",
		"off the globe":  "95\t2.33\tParis\tÎle-de-France\tFrance\n",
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
	t.Parallel()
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
