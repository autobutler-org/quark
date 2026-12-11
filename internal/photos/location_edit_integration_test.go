package photos_test

import (
	"encoding/json"
	"net/http"
	"slices"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

// metadataOf is GET /photos/metadata for rel, as the harness's caller.
func (h photoHarness) metadataOf(t *testing.T, rel string) photos.PhotoMetadataJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/metadata?relPath="+rel, "")
	var got photos.PhotoMetadataJSON
	if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &got) != nil {
		t.Fatalf("metadata %s = %d %s", rel, w.Code, w.Body.String())
	}
	return got
}

// TestSetPhotoLocation_Access: changing a location needs write on every
// photo named, and a refused batch changes none of them (#4175). The
// metadata says who may change it.
func TestSetPhotoLocation_Access(t *testing.T) {
	h := newPhotoHarness(t)
	*h.principal = accessutil.Principal{UserID: h.userID}
	h.grant(t, "shared", accessutil.Read)
	remove := `{"action":"remove","photos":[{"relPath":"shared/a.jpg"},{"relPath":"shared/sub/b.jpg"}]}`

	if got := h.metadataOf(t, "shared/a.jpg"); got.CanEditLocation {
		t.Error("a read-only caller is offered the location controls")
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/location", remove); w.Code != http.StatusForbidden {
		t.Errorf("read only = %d, want 403: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/location", `{"action":"remove","photos":[{"relPath":"private/c.jpg"}]}`); w.Code != http.StatusNotFound {
		t.Errorf("unreadable = %d, want 404: %s", w.Code, w.Body.String())
	}

	h.grant(t, "shared/sub", accessutil.Write)
	if w := h.do(http.MethodPost, "/api/v0/photos/location", remove); w.Code != http.StatusForbidden {
		t.Errorf("one photo read only = %d, want 403: %s", w.Code, w.Body.String())
	}
	if got := h.metadataOf(t, "shared/sub/b.jpg"); got.LocationOverridden || !got.CanEditLocation {
		t.Errorf("b.jpg after a refused batch: overridden %v, can edit %v; want untouched and editable", got.LocationOverridden, got.CanEditLocation)
	}
}

// TestSetPhotoLocation_SetRemoveRevert drives a batch through set, remove and
// revert, checks each answer in the metadata, refuses bad requests, and
// publishes one event per request naming every photo.
func TestSetPhotoLocation_SetRemoveRevert(t *testing.T) {
	h := newPhotoHarness(t)
	events, cancel := h.deps.EventBus.Subscribe("location-test")
	defer cancel()

	for _, tc := range []struct{ name, body string }{
		{"unknown action", `{"action":"move","photos":[{"relPath":"shared/a.jpg"}]}`},
		{"no photos", `{"action":"remove","photos":[]}`},
		{"bad position", `{"action":"set","latitude":95,"longitude":2,"photos":[{"relPath":"shared/a.jpg"}]}`},
		{"not a photo", `{"action":"remove","photos":[{"relPath":"shared/notes.txt"}]}`},
	} {
		if w := h.do(http.MethodPost, "/api/v0/photos/location", tc.body); w.Code != http.StatusBadRequest {
			t.Errorf("%s = %d, want 400: %s", tc.name, w.Code, w.Body.String())
		}
	}

	photos := `"photos":[{"relPath":"shared/a.jpg"},{"relPath":"/shared/sub/b.jpg"}]`
	want := []eventbus.PhotoRef{{RelPath: "shared/a.jpg"}, {RelPath: "shared/sub/b.jpg"}}
	for _, step := range []struct {
		body       string
		overridden bool
		position   []float64
	}{
		{`{"action":"set","latitude":48.8566,"longitude":2.3522,` + photos + `}`, true, []float64{48.8566, 2.3522}},
		{`{"action":"remove",` + photos + `}`, true, nil},
		{`{"action":"revert",` + photos + `}`, false, nil},
	} {
		if w := h.do(http.MethodPost, "/api/v0/photos/location", step.body); w.Code != http.StatusOK {
			t.Fatalf("%s = %d: %s", step.body, w.Code, w.Body.String())
		}
		select {
		case evt := <-events:
			data, _ := evt.Data.(eventbus.PhotosChanged)
			if evt.Kind != eventbus.EventPhotosChanged || !slices.Equal(data.Photos, want) {
				t.Errorf("event = %+v, want one photos_changed naming %v", evt, want)
			}
		case <-time.After(time.Second):
			t.Fatalf("%s published no event", step.body)
		}
		select {
		case evt := <-events:
			t.Errorf("%s published a second event %+v", step.body, evt)
		default:
		}
		for _, rel := range []string{"shared/a.jpg", "shared/sub/b.jpg"} {
			got := h.metadataOf(t, rel)
			var position []float64
			if got.Exif != nil && got.Exif.Latitude != nil {
				position = []float64{*got.Exif.Latitude, *got.Exif.Longitude}
			}
			if got.LocationOverridden != step.overridden || !slices.Equal(position, step.position) {
				t.Errorf("after %s, %s: overridden %v at %v, want %v at %v",
					step.body, rel, got.LocationOverridden, position, step.overridden, step.position)
			}
		}
	}
}
