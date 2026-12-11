package photos_test

import (
	"encoding/json"
	"net/http"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// TestAdjustPhotoDates: only someone who can write to a photo's folder can
// correct its date, a reader sees it with no edit offered, one request
// publishes one event however many photos it changes, and the metadata shows
// the correction and Revert takes it away (#4174).
func TestAdjustPhotoDates(t *testing.T) {
	h := newPhotoHarness(t)
	events, cancel := h.deps.EventBus.Subscribe("date-test")
	defer cancel()
	*h.principal = accessutil.Principal{UserID: h.userID}
	const set = `{"action":"set","takenAt":"1994-07-01T12:00:00+02:00","photos":[{"relPath":"shared/a.jpg"},{"relPath":"shared/sub/b.jpg"}]}`

	if w := h.do(http.MethodPost, "/api/v0/photos/date", set); w.Code != http.StatusNotFound {
		t.Fatalf("no access = %d, want 404: %s", w.Code, w.Body.String())
	}
	h.grant(t, "shared", accessutil.Read)
	if w := h.do(http.MethodPost, "/api/v0/photos/date", set); w.Code != http.StatusForbidden {
		t.Fatalf("read only = %d, want 403: %s", w.Code, w.Body.String())
	}
	if meta := h.dateMetadata(t, "shared/a.jpg"); meta.CanEditDate {
		t.Error("a reader is offered the edit")
	}
	mixed := `{"action":"revert","photos":[{"relPath":"shared/a.jpg"},{"relPath":"private/c.jpg"}]}`
	h.grant(t, "shared", accessutil.Write)
	if w := h.do(http.MethodPost, "/api/v0/photos/date", mixed); w.Code != http.StatusNotFound {
		t.Fatalf("one unreadable photo = %d, want 404 for all: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/date", `{"action":"set","takenAt":"1994-07-01","photos":[{"relPath":"shared/a.jpg"}]}`); w.Code != http.StatusBadRequest {
		t.Fatalf("a date with no zone = %d, want 400", w.Code)
	}

	w := h.do(http.MethodPost, "/api/v0/photos/date", set)
	if w.Code != http.StatusOK {
		t.Fatalf("set = %d: %s", w.Code, w.Body.String())
	}
	var resp struct {
		Changed  int               `json:"changed"`
		Previous []json.RawMessage `json:"previous"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil || resp.Changed != 2 || len(resp.Previous) != 2 {
		t.Fatalf("set response = %s, %v; want 2 changed with 2 previous", w.Body.String(), err)
	}
	select {
	case evt := <-events:
		changed, ok := evt.Data.(eventbus.PhotoDatesChanged)
		if evt.Kind != eventbus.EventPhotoDatesChanged || !ok || len(changed.Photos) != 2 {
			t.Fatalf("event = %+v, want one photo_dates_changed naming both photos", evt)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("no event published")
	}
	select {
	case evt := <-events:
		t.Fatalf("a second event: %+v", evt)
	case <-time.After(50 * time.Millisecond):
	}

	meta := h.dateMetadata(t, "shared/a.jpg")
	if !meta.CanEditDate || meta.Date == nil || !meta.Date.Edited || meta.Date.TakenAt != "1994-07-01T12:00:00+02:00" {
		t.Fatalf("metadata after set = %+v, want the correction, editable", meta)
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/date", `{"action":"revert","photos":[{"relPath":"shared/a.jpg"}]}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d: %s", w.Code, w.Body.String())
	}
	if meta := h.dateMetadata(t, "shared/a.jpg"); meta.Date != nil {
		t.Fatalf("metadata after revert = %+v, want no date: the file records none", meta.Date)
	}
}

// photoDateMetadata is the part of GET /photos/metadata about the date.
type photoDateMetadata struct {
	CanEditDate bool `json:"canEditDate"`
	Date        *struct {
		TakenAt string `json:"takenAt"`
		Edited  bool   `json:"edited"`
	} `json:"date"`
}

func (h photoHarness) dateMetadata(t *testing.T, rel string) photoDateMetadata {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/metadata?relPath="+rel, "")
	if w.Code != http.StatusOK {
		t.Fatalf("metadata %s = %d: %s", rel, w.Code, w.Body.String())
	}
	var resp photoDateMetadata
	if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
		t.Fatal(err)
	}
	return resp
}
