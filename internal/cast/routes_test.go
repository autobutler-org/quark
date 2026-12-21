package cast

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/color"
	"image/jpeg"
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/thumbnails"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
	"github.com/gin-gonic/gin"
)

type castHarness struct {
	engine   *gin.Engine
	tv       *fakeTV
	database *db.DatabaseSqlc
	bob      db.User
	source   PhotoSource
}

// newCastHarness acts as bob, who can read wide.jpg, private.jpg and clip.mp4
// but not alice.jpg.
func newCastHarness(t *testing.T, multiInstance bool) castHarness {
	t.Helper()
	storage := testkit.NewSystemStorage(t)
	database := dbtest.NewDB(t)
	bob := testkit.CreateUser(t, database, "bob")

	var wide bytes.Buffer
	img := image.NewGray(image.Rect(0, 0, 40, 20))
	img.SetGray(1, 1, color.Gray{Y: 200})
	if err := jpeg.Encode(&wide, img, nil); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"wide.jpg", "private.jpg", "alice.jpg", "clip.mp4"} {
		if err := os.WriteFile(filepath.Join(storage.FilesPath, name), wide.Bytes(), 0o600); err != nil {
			t.Fatal(err)
		}
		if name != "alice.jpg" {
			testkit.GrantPathAccess(t, database, bob.ID, name, accessutil.Read)
		}
	}
	unlocks := visibilityutil.NewUnlockStore(visibilityutil.NewUnlockStoreParams{})
	tv := newFakeTV(t)
	castRouter := NewRouter(Deps{
		Database:      database,
		Manager:       newTestManager(t, tv),
		MultiInstance: multiInstance,
		PhotoUnlocks:  unlocks,
		Storage:       storage.Service,
		Thumbnails: thumbnails.NewRouter(thumbnails.Deps{
			Database: database, PhotoUnlocks: unlocks, Storage: storage.Service, VFSRegistry: storage.Registry,
		}),
	}).(*router)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: bob.ID}),
		testkit.WithUser(bob.ID, "bob"),
		testkit.WithRouter(castRouter),
	)
	return castHarness{engine: engine, tv: tv, database: database, bob: bob, source: castRouter.source}
}

func castBody(names ...string) startRequest {
	req := startRequest{TargetID: "uuid:tv-1", IntervalSeconds: 60}
	for _, name := range names {
		req.Photos = append(req.Photos, Photo{RelPath: name})
	}
	return req
}

func TestCastRoutes(t *testing.T) {
	h := newCastHarness(t, false)

	w := testkit.DoGet(h.engine, "/api/v0/cast/targets")
	if w.Code != http.StatusOK || w.Body.String() != `{"targets":[{"id":"uuid:tv-1","name":"Living room TV"}]}` {
		t.Fatalf("targets = %d %s", w.Code, w.Body)
	}
	if w = testkit.DoGet(h.engine, "/api/v0/cast"); w.Body.String() != `{"cast":null}` {
		t.Errorf("idle cast = %s", w.Body)
	}

	// The photo bob turned reaches the TV turned.
	if err := h.database.Queries.UpsertPhotoRotation(t.Context(), db.UpsertPhotoRotationParams{RelPath: "wide.jpg", RotationQuarters: 1}); err != nil {
		t.Fatal(err)
	}
	// The private collection is locked, the video cannot be shown, and
	// alice's photo is not bob's to see.
	if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
		Ctx: t.Context(), Queries: h.database.Queries, UserID: h.bob.ID,
		State: visibilityutil.StatePrivate, Marked: true, Photos: []visibilityutil.Photo{{RelPath: "private.jpg"}},
	}); err != nil {
		t.Fatal(err)
	}
	w = testkit.DoJSON(h.engine, http.MethodPost, "/api/v0/cast", castBody("clip.mp4", "alice.jpg", "private.jpg", "wide.jpg"))
	var state State
	if err := json.Unmarshal(w.Body.Bytes(), &state); err != nil || w.Code != http.StatusOK {
		t.Fatalf("start = %d %s", w.Code, w.Body)
	}
	if state.Count != 1 || state.Photo.RelPath != "wide.jpg" {
		t.Errorf("state = %+v, want only wide.jpg", state)
	}
	uri := h.tv.lastURI()
	_, body, _ := fetch(t, uri)
	config, err := jpeg.DecodeConfig(bytes.NewReader([]byte(body)))
	if err != nil || config.Width != 20 || config.Height != 40 {
		t.Errorf("the TV got a %dx%d photo (%v), want it turned to 20x40", config.Width, config.Height, err)
	}

	if w = testkit.DoJSON(h.engine, http.MethodPost, "/api/v0/cast/command", commandRequest{Action: "louder"}); w.Code != http.StatusBadRequest {
		t.Errorf("an unknown command = %d", w.Code)
	}
	if w = testkit.DoJSON(h.engine, http.MethodPost, "/api/v0/cast/command", commandRequest{Action: CommandPause}); w.Code != http.StatusOK {
		t.Errorf("pause = %d %s", w.Code, w.Body)
	}
	if w = testkit.DoJSON(h.engine, http.MethodDelete, "/api/v0/cast", nil); w.Code != http.StatusNoContent {
		t.Errorf("stop = %d", w.Code)
	}
	if resp, err := http.Get(uri); err == nil {
		resp.Body.Close()
		t.Error("the photo is still served after the stop")
	}
}

func TestCastRefusals(t *testing.T) {
	h := newCastHarness(t, false)
	for name, tc := range map[string]struct {
		body any
		want int
	}{
		"nothing readable": {castBody("alice.jpg"), http.StatusUnprocessableEntity},
		"no photos":        {castBody(), http.StatusUnprocessableEntity},
		"unknown TV":       {startRequest{TargetID: "x", Photos: []Photo{{RelPath: "wide.jpg"}}}, http.StatusNotFound},
		"too fast":         {startRequest{TargetID: "uuid:tv-1", IntervalSeconds: 1}, http.StatusBadRequest},
		"not JSON":         {"nope", http.StatusBadRequest},
	} {
		if w := testkit.DoJSON(h.engine, http.MethodPost, "/api/v0/cast", tc.body); w.Code != tc.want {
			t.Errorf("%s = %d %s, want %d", name, w.Code, w.Body, tc.want)
		}
	}
	if w := testkit.DoJSON(h.engine, http.MethodPost, "/api/v0/cast/command", commandRequest{Action: CommandNext}); w.Code != http.StatusNotFound {
		t.Errorf("a command with no cast = %d", w.Code)
	}
}

func TestCastIsOffInMultiInstanceMode(t *testing.T) {
	h := newCastHarness(t, true)
	if w := testkit.DoGet(h.engine, "/api/v0/cast/targets"); w.Body.String() != `{"targets":[]}` {
		t.Errorf("targets = %s", w.Body)
	}
	if w := testkit.DoJSON(h.engine, http.MethodPost, "/api/v0/cast", castBody("wide.jpg")); w.Code != http.StatusConflict {
		t.Errorf("start = %d", w.Code)
	}
}

func TestAnAccountTurnedOffRendersNothing(t *testing.T) {
	h := newCastHarness(t, false)
	photo := Photo{RelPath: "wide.jpg"}
	if _, err := h.source(t.Context(), Caller{UserID: h.bob.ID}, photo); err != nil {
		t.Fatal(err)
	}
	if _, err := h.database.Db.ExecContext(context.Background(), "UPDATE users SET status = 'disabled' WHERE id = $1", h.bob.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := h.source(t.Context(), Caller{UserID: h.bob.ID}, photo); err != errAccountOff {
		t.Errorf("err = %v, want errAccountOff", err)
	}
}
