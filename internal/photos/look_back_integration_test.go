package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

// lookBackNames is the file names a look-back answered with, in order, each
// with how many years ago it was.
func lookBackNames(t *testing.T, h photoHarness) (photos.LookBackResponse, []string) {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/look-back?utcOffset=0", "")
	if w.Code != http.StatusOK {
		t.Fatalf("look-back = %d: %s", w.Code, w.Body.String())
	}
	var resp photos.LookBackResponse
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, p := range resp.Photos {
		names = append(names, p.RelPath)
	}
	return resp, names
}

// TestLookBack is #3497's acceptance criteria: photos from this calendar day
// and week in earlier years appear and nothing else does; a photo the
// account cannot read, an archived photo and a dismissed photo never do;
// and turning the look-back off empties it.
func TestLookBack(t *testing.T) {
	today := time.Now().UTC()
	if today.Month() == time.February && today.Day() == 29 {
		t.Skip("a leap day looks back to the 28th; the day maths test covers it")
	}
	h := newPhotoHarness(t)
	ctx := context.Background()
	on := func(yearsAgo, days int) time.Time {
		return time.Date(today.Year()-yearsAgo, today.Month(), today.Day()+days, 12, 0, 0, 0, time.UTC)
	}
	dated := map[string]time.Time{
		"shared/last-year.jpg":   on(1, 0),
		"shared/two-years.jpg":   on(2, 0),
		"shared/week.jpg":        on(3, 2),
		"shared/far.jpg":         on(1, 20),
		"shared/this-year.jpg":   on(0, -1),
		"shared/archived.jpg":    on(1, 0),
		"shared/dismissed.jpg":   on(4, -1),
		"private/not-shared.jpg": on(1, 0),
	}
	for rel, at := range dated {
		h.writeJPEG(t, rel)
		if err := h.database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
			RelPath: rel, TakenAt: sql.NullTime{Time: at, Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	// Never dated: a look-back never opens a file to read a date.
	h.writeJPEG(t, "shared/undated.jpg")
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}

	if w := h.do(http.MethodPost, "/api/v0/photos/visibility",
		`{"state":"archived","marked":true,"photos":[{"serial":"","relPath":"shared/archived.jpg"}]}`); w.Code != http.StatusOK {
		t.Fatalf("archive = %d: %s", w.Code, w.Body.String())
	}

	resp, names := lookBackNames(t, h)
	want := []string{"shared/last-year.jpg", "shared/two-years.jpg", "shared/week.jpg", "shared/dismissed.jpg"}
	if !resp.Enabled || !slices.Equal(names, want) {
		t.Fatalf("look-back = %v %v, want enabled %v", resp.Enabled, names, want)
	}
	if p := resp.Photos[0]; p.YearsAgo != 1 || !p.SameDay || p.TakenAt != dated[p.RelPath].Unix() {
		t.Errorf("first photo = %+v, want one year ago on the same day", p)
	}
	if p := resp.Photos[2]; p.YearsAgo != 3 || p.SameDay {
		t.Errorf("week photo = %+v, want three years ago, another day", p)
	}

	// Dismissing is the account's own, and sticks.
	if w := h.do(http.MethodPost, "/api/v0/photos/look-back/dismiss", `{"relPath":"shared/dismissed.jpg"}`); w.Code != http.StatusNoContent {
		t.Fatalf("dismiss = %d: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/look-back/dismiss", `{"relPath":"shared/dismissed.jpg"}`); w.Code != http.StatusNoContent {
		t.Fatalf("dismiss again = %d: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/look-back/dismiss", `{"relPath":"private/not-shared.jpg"}`); w.Code != http.StatusNotFound {
		t.Errorf("dismiss an unreadable photo = %d, want 404", w.Code)
	}
	if _, names = lookBackNames(t, h); !slices.Equal(names, want[:3]) {
		t.Errorf("after dismissing = %v, want %v", names, want[:3])
	}
	stored, err := usersettingsutil.Load(ctx, usersettingsutil.LoadParams{Queries: h.database.Queries, UserID: h.userID})
	if err != nil {
		t.Fatal(err)
	}
	if got := stored.Settings.LookBackDismissed; len(got) != 1 || got[0] != usersettingsutil.LookBackKey("", "shared/dismissed.jpg") {
		t.Errorf("stored dismissals = %v, want the one photo's key", got)
	}

	// Off removes it completely.
	off := false
	stored.Settings.LookBackEnabled = &off
	if _, err := usersettingsutil.Save(ctx, usersettingsutil.SaveParams{Queries: h.database.Queries, UserID: h.userID, Settings: stored.Settings}); err != nil {
		t.Fatal(err)
	}
	if resp, names = lookBackNames(t, h); resp.Enabled || len(names) != 0 || resp.Total != 0 {
		t.Errorf("turned off = %+v, want disabled and empty", resp)
	}
}

// TestLookBack_RefusesAnOffsetNoZoneUses: utcOffset is checked as the
// timeline checks it.
func TestLookBack_RefusesAnOffsetNoZoneUses(t *testing.T) {
	h := newPhotoHarness(t)
	for _, offset := range []string{"900", "east"} {
		if w := h.do(http.MethodGet, "/api/v0/photos/look-back?utcOffset="+offset, ""); w.Code != http.StatusBadRequest {
			t.Errorf("utcOffset=%s = %d, want 400", offset, w.Code)
		}
	}
}
