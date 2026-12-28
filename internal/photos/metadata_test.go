package photos_test

import (
	"context"
	"math"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// --- RoundTo ---

func TestRoundTo(t *testing.T) {
	t.Parallel()
	cases := []struct {
		in       float64
		decimals int
		want     float64
	}{
		{1.006, 2, 1.01}, // 1.005 is not IEEE-754 representable — use 1.006
		{1.004, 2, 1.0},
		{3.14159, 2, 3.14},
		{0.0, 2, 0.0},
		{-1.236, 2, -1.24},
		{2.7, 0, 3.0},
		{2.3, 0, 2.0},
		{37.123456789, 6, 37.123457},
	}
	for _, tc := range cases {
		got := photos.RoundTo(tc.in, tc.decimals)
		if math.Abs(got-tc.want) > 1e-9 {
			t.Errorf("RoundTo(%v, %d) = %v, want %v", tc.in, tc.decimals, got, tc.want)
		}
	}
}

// --- SummarizeExif ---

func TestSummarizeExif_NilData_ReturnsNilFields(t *testing.T) {
	t.Parallel()
	// nil ExifData: no fields set — should return nil.
	data := &photos.ExifData{}
	result := photos.SummarizeExif(data)
	if result != nil {
		t.Errorf("expected nil for empty ExifData, got %+v", result)
	}
}

func TestSummarizeExif(t *testing.T) {
	t.Parallel()
	dt := time.Date(2024, 6, 15, 12, 30, 0, 0, time.UTC)
	cases := []struct {
		name  string
		data  *photos.ExifData
		check func(t *testing.T, got *photos.ExifSummary)
	}{
		{
			name: "make",
			data: &photos.ExifData{Make: "Apple"},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.Make == nil || *got.Make != "Apple" {
					t.Errorf("Make = %v, want Apple", got.Make)
				}
			},
		},
		{
			name: "model",
			data: &photos.ExifData{Model: "iPhone 16 Pro"},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.Model == nil || *got.Model != "iPhone 16 Pro" {
					t.Errorf("Model = %v, want iPhone 16 Pro", got.Model)
				}
			},
		},
		{
			name: "date taken",
			data: &photos.ExifData{DateTaken: &dt},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.DateTaken == nil || *got.DateTaken != "2024-06-15T12:30:00Z" {
					t.Errorf("DateTaken = %v, want 2024-06-15T12:30:00Z", got.DateTaken)
				}
			},
		},
		{
			name: "ISO",
			data: &photos.ExifData{ISO: 800},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.ISO == nil || *got.ISO != 800 {
					t.Errorf("ISO = %v, want 800", got.ISO)
				}
			},
		},
		{
			name: "aperture",
			data: &photos.ExifData{Aperture: 1.8},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.Aperture == nil || math.Abs(*got.Aperture-1.8) > 1e-9 {
					t.Errorf("Aperture = %v, want 1.8", got.Aperture)
				}
			},
		},
		{
			name: "shutter speed fraction",
			data: &photos.ExifData{ShutterSpeed: [2]int64{1, 250}},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.ShutterSpeed == nil || *got.ShutterSpeed != "1/250" {
					t.Errorf("ShutterSpeed = %v, want 1/250", got.ShutterSpeed)
				}
			},
		},
		{
			name: "shutter speed reducible",
			data: &photos.ExifData{ShutterSpeed: [2]int64{2, 1000}},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.ShutterSpeed == nil || *got.ShutterSpeed != "1/500" {
					t.Errorf("ShutterSpeed = %v, want 1/500", got.ShutterSpeed)
				}
			},
		},
		{
			name: "shutter speed zero",
			data: &photos.ExifData{ShutterSpeed: [2]int64{0, 1}},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.ShutterSpeed == nil || *got.ShutterSpeed != "0" {
					t.Errorf("ShutterSpeed = %v, want 0", got.ShutterSpeed)
				}
			},
		},
		{
			name: "GPS rounded",
			data: &photos.ExifData{HasGPS: true, Latitude: 37.7749295, Longitude: -122.4194155},
			check: func(t *testing.T, got *photos.ExifSummary) {
				if got.Latitude == nil || got.Longitude == nil {
					t.Fatal("expected GPS fields")
				}
				if math.Abs(*got.Latitude-37.774930) > 1e-5 {
					t.Errorf("Latitude = %v, want ~37.774930", *got.Latitude)
				}
				if math.Abs(*got.Longitude-(-122.419416)) > 1e-5 {
					t.Errorf("Longitude = %v, want ~-122.419416", *got.Longitude)
				}
			},
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := photos.SummarizeExif(tc.data)
			if got == nil {
				t.Fatal("expected non-nil summary")
			}
			tc.check(t, got)
		})
	}
}

func TestSummarizeExif_WithGPS_NamesThePlace(t *testing.T) {
	t.Parallel()
	data := &photos.ExifData{HasGPS: true, Latitude: 48.8530, Longitude: 2.3499}
	result := photos.SummarizeExif(data)
	if result == nil || result.Place == nil {
		t.Fatal("expected a place name")
	}
	if *result.Place != "Paris, France" {
		t.Errorf("Place = %q, want %q", *result.Place, "Paris, France")
	}
}

func TestSummarizeExif_NoFixOrFarAway_NoPlace(t *testing.T) {
	t.Parallel()
	for name, data := range map[string]*photos.ExifData{
		// 0,0 is what a camera writes with no fix; it is not a place.
		"no fix":    {HasGPS: true},
		"mid-ocean": {HasGPS: true, Latitude: 0, Longitude: -140},
	} {
		t.Run(name, func(t *testing.T) {
			result := photos.SummarizeExif(data)
			if result == nil || result.Latitude == nil {
				t.Fatal("expected the coordinates to stay")
			}
			if result.Place != nil {
				t.Errorf("Place = %q, want none", *result.Place)
			}
		})
	}
}

func TestSummarizeExif_GPSFalse_NoCoords(t *testing.T) {
	t.Parallel()
	data := &photos.ExifData{HasGPS: false, Latitude: 37.7, Longitude: -122.4}
	result := photos.SummarizeExif(data)
	// HasGPS=false means no GPS in the result (the coordinates are noise).
	if result != nil && result.Latitude != nil {
		t.Errorf("expected no GPS in result when HasGPS=false")
	}
}

// --- FindLivePhotoVideo ---

// memFS is a MemVFS holding an empty file at each path.
func memFS(t *testing.T, paths ...string) vfs.VFS {
	t.Helper()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for _, p := range paths {
		if err := fsys.Write(context.Background(), p, strings.NewReader("fake"), vfs.WriteOptions{}); err != nil {
			t.Fatalf("write %s: %v", p, err)
		}
	}
	return fsys
}

func TestFindLivePhotoVideo(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name    string
		files   []string
		relPath string
		want    string
	}{
		{"not an image a Live Photo can be", []string{"doc.pdf", "doc.mov"}, "doc.pdf", ""},
		{"no video sibling", []string{"photo.jpg"}, "photo.jpg", ""},
		{"mov sibling", []string{"photo.jpg", "photo.mov"}, "photo.jpg", "photo.mov"},
		{"spelled as stored", []string{"burst.heic", "burst.MOV"}, "burst.heic", "burst.MOV"},
		// The returned path keeps relPath's directory with the video's real
		// name: the client is handed it as livePhotoVideoPath.
		{"nested", []string{"albums/2024/photo.jpg", "albums/2024/photo.mov"}, "albums/2024/photo.jpg", "albums/2024/photo.mov"},
		{"leading slash kept", []string{"albums/photo.jpg", "albums/photo.mov"}, "/albums/photo.jpg", "/albums/photo.mov"},
		// A Live Photo's companion is a .mov, so it wins over a .mp4.
		{"mov over mp4", []string{"photo.jpg", "photo.mp4", "photo.mov"}, "photo.jpg", "photo.mov"},
		{"mp4 alone", []string{"photo.jpg", "photo.mp4"}, "photo.jpg", "photo.mp4"},
		// A video whose stem merely starts with the image's is another file.
		{"different stem", []string{"photo.jpg", "photo-2.mov"}, "photo.jpg", ""},
		{"sibling folder only", []string{"photo.jpg", "other/photo.mov"}, "photo.jpg", ""},
		{"missing folder", nil, "gone/photo.jpg", ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := photos.FindLivePhotoVideo(context.Background(), memFS(t, tc.files...), tc.relPath)
			if got != tc.want {
				t.Errorf("FindLivePhotoVideo(%q) = %q, want %q", tc.relPath, got, tc.want)
			}
		})
	}
}
