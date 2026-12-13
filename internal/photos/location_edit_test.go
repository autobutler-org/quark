package photos_test

import (
	"bytes"
	"context"
	"errors"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// setLocation runs [photos.SetLocation] on the internal drive's paths.
func setLocation(t *testing.T, params photos.SetLocationParams, paths ...string) {
	t.Helper()
	params.Ctx = context.Background()
	for _, p := range paths {
		params.Photos = append(params.Photos, photos.DuplicatePhoto{RelPath: p})
	}
	if _, err := photos.SetLocation(params); err != nil {
		t.Fatalf("SetLocation(%s, %v): %v", params.Action, paths, err)
	}
}

// TestSetLocation_Refuses an unknown action, a position no map can place,
// and an empty or oversized batch, and changes nothing.
func TestSetLocation_Refuses(t *testing.T) {
	database := dbtest.NewDB(t)
	one := []photos.DuplicatePhoto{{RelPath: "a.jpg"}}
	for _, tc := range []struct {
		name   string
		params photos.SetLocationParams
		want   error
	}{
		{"unknown action", photos.SetLocationParams{Action: "move", Photos: one}, photos.ErrUnknownLocationAction},
		{"latitude out of range", photos.SetLocationParams{Action: photos.LocationActionSet, Latitude: 91, Longitude: 1, Photos: one}, photos.ErrInvalidLocation},
		{"zero zero", photos.SetLocationParams{Action: photos.LocationActionSet, Photos: one}, photos.ErrInvalidLocation},
		{"no photos", photos.SetLocationParams{Action: photos.LocationActionRemove}, photos.ErrLocationPhotoCount},
		{"too many photos", photos.SetLocationParams{
			Action: photos.LocationActionRemove, Photos: make([]photos.DuplicatePhoto, photos.MaxLocationPhotos+1),
		}, photos.ErrLocationPhotoCount},
	} {
		t.Run(tc.name, func(t *testing.T) {
			tc.params.Ctx, tc.params.Queries = context.Background(), database.Queries
			if _, err := photos.SetLocation(tc.params); !errors.Is(err, tc.want) {
				t.Fatalf("SetLocation = %v, want %v", err, tc.want)
			}
		})
	}
	if rows, err := database.Queries.ListPhotoLocationEdits(context.Background()); err != nil || len(rows) != 0 {
		t.Fatalf("edits after refused calls = %+v, %v, want none", rows, err)
	}
}

// TestMetadata_LocationEdit: the info panel shows a location set by hand
// in place of the file's, nothing once it is removed though the file still
// holds GPS, and the file's own again after a revert. The file is never
// written.
func TestMetadata_LocationEdit(t *testing.T) {
	ctx := context.Background()
	source := gpsJPEG(t, 1, 55.9533, -3.1883)
	mem := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	if err := mem.Write(ctx, "trip/a.jpg", bytes.NewReader(source), vfs.WriteOptions{}); err != nil {
		t.Fatal(err)
	}
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, mem); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	q := database.Queries
	metadata := func() photos.MetadataResult {
		t.Helper()
		result, err := photos.Metadata(photos.MetadataParams{Ctx: ctx, Queries: q, Registry: registry, RelPath: "/trip/a.jpg"})
		if err != nil {
			t.Fatal(err)
		}
		return result
	}
	position := func(r photos.MetadataResult) []float64 {
		if r.Exif == nil || r.Exif.Latitude == nil || r.Exif.Longitude == nil {
			return nil
		}
		return []float64{*r.Exif.Latitude, *r.Exif.Longitude}
	}

	if got := metadata(); got.LocationOverridden || !slices.Equal(position(got), []float64{55.9533, -3.1883}) {
		t.Fatalf("before any edit: overridden %v at %v, want the file's own", got.LocationOverridden, position(got))
	}

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionSet, Latitude: 48.8566123, Longitude: 2.3522}, "trip/a.jpg")
	got := metadata()
	if !got.LocationOverridden || !slices.Equal(position(got), []float64{48.856612, 2.3522}) {
		t.Errorf("after set: overridden %v at %v, want 48.856612, 2.3522", got.LocationOverridden, position(got))
	}
	if got.Exif.Place == nil || *got.Exif.Place == "" {
		t.Errorf("after set: no place named for the new position")
	}

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionRemove}, "trip/a.jpg")
	if got := metadata(); !got.LocationOverridden || position(got) != nil || got.Exif.Place != nil {
		t.Errorf("after remove: overridden %v at %v, place %v, want no location", got.LocationOverridden, position(got), got.Exif.Place)
	}

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionRevert}, "trip/a.jpg")
	if got := metadata(); got.LocationOverridden || !slices.Equal(position(got), []float64{55.9533, -3.1883}) {
		t.Errorf("after revert: overridden %v at %v, want the file's own", got.LocationOverridden, position(got))
	}

	f, err := mem.Open(ctx, "trip/a.jpg")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	onDisk := new(bytes.Buffer)
	if _, err := onDisk.ReadFrom(f); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(onDisk.Bytes(), source) {
		t.Error("the file changed on disk")
	}
}

// TestLocations_Edits: a removed location takes a photo off the map and
// out of pending, a pin places a photo the file left unplaced and moves one
// it placed, and a revert puts the file's own position back.
func TestLocations_Edits(t *testing.T) {
	database := dbtest.NewDB(t)
	registry := newPhotoRegistry(t, "gone.jpg", "moved.jpg", "pinned.jpg", "unread.jpg")
	q := database.Queries
	seedLocation(t, q, "gone.jpg", 55.95, -3.19, true, time.Date(2024, 6, 1, 0, 0, 0, 0, time.UTC))
	seedLocation(t, q, "moved.jpg", 55.96, -3.18, true, time.Date(2025, 6, 1, 0, 0, 0, 0, time.UTC))
	seedLocation(t, q, "pinned.jpg", 0, 0, false, time.Date(2026, 6, 1, 0, 0, 0, 0, time.UTC))

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionRemove}, "gone.jpg", "unread.jpg")
	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionSet, Latitude: 48.85, Longitude: 2.35}, "moved.jpg", "/pinned.jpg")

	locate := func() photos.LocationsResult {
		t.Helper()
		got, err := photos.Locations(photos.LocationsParams{List: photos.ListPhotosParams{
			Ctx: context.Background(), Registry: registry, Access: systemAccess(t), Queries: q,
		}})
		if err != nil {
			t.Fatal(err)
		}
		return got
	}
	got := locate()
	if len(got.Points) != 2 || got.Points[0].RelPath != "pinned.jpg" || got.Points[1].RelPath != "moved.jpg" {
		t.Fatalf("points = %+v, want pinned.jpg (newest) then moved.jpg", got.Points)
	}
	if p := got.Points[0]; p.Lat != 48.85 || p.Lon != 2.35 || p.TakenAt != time.Date(2026, 6, 1, 0, 0, 0, 0, time.UTC).Unix() {
		t.Errorf("pinned.jpg = %+v, want 48.85, 2.35 with its capture date", p)
	}
	if got.Located != 2 || got.Unlocated != 2 || got.Pending != 0 {
		t.Errorf("counts = located %d unlocated %d pending %d, want 2/2/0", got.Located, got.Unlocated, got.Pending)
	}

	setLocation(t, photos.SetLocationParams{Queries: q, Action: photos.LocationActionRevert}, "gone.jpg", "moved.jpg")
	got = locate()
	positions := map[string][2]float64{}
	for _, p := range got.Points {
		positions[p.RelPath] = [2]float64{p.Lat, p.Lon}
	}
	if positions["gone.jpg"] != [2]float64{55.95, -3.19} || positions["moved.jpg"] != [2]float64{55.96, -3.18} || len(positions) != 3 {
		t.Errorf("after revert = %v, want gone.jpg and moved.jpg back at their EXIF positions", positions)
	}
}
