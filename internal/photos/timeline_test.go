package photos_test

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

// timelineLibrary is six photos with capture dates over four months, a burst
// taken across midnight at the end of January among them, and the database
// holding their dates.
func timelineLibrary(t *testing.T) photos.ListPhotosParams {
	t.Helper()
	dates := map[string]time.Time{
		"mar.jpg":  time.Date(2025, 3, 10, 12, 0, 0, 0, time.UTC),
		"feb.jpg":  time.Date(2025, 2, 15, 12, 0, 0, 0, time.UTC),
		"b1.jpg":   time.Date(2025, 1, 31, 23, 59, 59, 0, time.UTC),
		"b2.jpg":   time.Date(2025, 2, 1, 0, 0, 0, 0, time.UTC),
		"jan.jpg":  time.Date(2025, 1, 5, 12, 0, 0, 0, time.UTC),
		"late.jpg": time.Date(2024, 12, 31, 23, 30, 0, 0, time.UTC),
	}
	files := map[string]string{}
	database := dbtest.NewDB(t)
	for name, at := range dates {
		files[name] = "x"
		hash := sql.NullString{}
		if name == "b1.jpg" || name == "b2.jpg" {
			hash = sql.NullString{String: stackHash, Valid: true}
		}
		if err := database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
			RelPath: name, Dhash: hash, TakenAt: sql.NullTime{Time: at, Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	return photos.ListPhotosParams{
		Ctx: context.Background(), Registry: twoDevices(t, files, nil), Access: systemAccess(t),
		Sort: photos.SortTaken, Order: photos.OrderDesc, Queries: database.Queries, Stacks: true,
	}
}

func monthsOf(result photos.PhotoTimelineResult) string {
	var parts []string
	for _, m := range result.Months {
		parts = append(parts, fmt.Sprintf("%d-%02d:%d", m.Year, m.Month, m.Count))
	}
	return fmt.Sprint(parts)
}

// TestPhotoTimeline_CountsMonthsInTheListingsOrder: the timeline is one
// entry per month in the order ListPhotos pages the library (#4494), and the
// photo at every offset of the listing falls in the month the counts place
// it in. The burst, listed from its earlier frame across midnight, counts
// whole in January, the month of the first of them.
func TestPhotoTimeline_CountsMonthsInTheListingsOrder(t *testing.T) {
	library := timelineLibrary(t)
	result, err := photos.PhotoTimeline(photos.PhotoTimelineParams{Library: library})
	if err != nil {
		t.Fatal(err)
	}
	if want := "[2025-03:1 2025-02:1 2025-01:3 2024-12:1]"; monthsOf(result) != want {
		t.Errorf("months = %s, want %s", monthsOf(result), want)
	}
	if result.Total != 6 {
		t.Errorf("total = %d, want 6", result.Total)
	}

	library.Limit = 50
	page, err := photos.ListPhotos(library)
	if err != nil {
		t.Fatal(err)
	}
	if page.Total != result.Total {
		t.Fatalf("ListPhotos total %d, timeline total %d", page.Total, result.Total)
	}
	offset := 0
	for _, month := range result.Months {
		first := page.Photos[offset]
		at := time.Unix(first.TakenAt, 0).UTC()
		if at.Year() != month.Year || int(at.Month()) != month.Month {
			t.Errorf("offset %d is %s, taken %s, but the timeline starts %d-%02d there",
				offset, first.RelPath, at, month.Year, month.Month)
		}
		offset += month.Count
	}
}

// TestPhotoTimeline_Refuses keeps the locked private collection check.
func TestPhotoTimeline_Refuses(t *testing.T) {
	t.Parallel()
	params := photos.PhotoTimelineParams{Library: timelineLibrary(t)}
	params.Library.Collection = visibilityutil.CollectionPrivate
	if _, err := photos.PhotoTimeline(params); !errors.Is(err, visibilityutil.ErrLocked) {
		t.Errorf("err = %v, want %v", err, visibilityutil.ErrLocked)
	}
}
