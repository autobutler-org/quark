package photos_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"net/http"
	"reflect"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
)

// autoAdjust asks for a photo's auto-fix adjustments.
func (h photoHarness) autoAdjust(t *testing.T, rel string) (int, photos.Adjustments) {
	t.Helper()
	w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust/auto", adjustBody(t, map[string]any{"relPath": rel}))
	var body struct {
		Adjustments photos.Adjustments `json:"adjustments"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &body)
	return w.Code, body.Adjustments
}

// Auto-fix reads the photo and answers with levels, saving nothing: a blue
// cast gets a lower blue gamma, a black photo nothing, and a photo the
// caller cannot read is not found (#4197).
func TestPhotoAutoFix_Endpoint(t *testing.T) {
	h := newPhotoHarness(t)
	img := image.NewRGBA(image.Rect(0, 0, 60, 40))
	for y := range 40 {
		for x := range 60 {
			v := uint8(40 + x)
			img.SetRGBA(x, y, color.RGBA{R: v, G: v + 5, B: v + 30, A: 255})
		}
	}
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	h.put(t, "shared/blue.png", buf.Bytes())
	before := h.fileSHA(t, "shared/blue.png")

	code, adj := h.autoAdjust(t, "shared/blue.png")
	if code != http.StatusOK || adj.Levels.RGB == nil || adj.Levels.Blue == nil || adj.Levels.Blue.Gamma >= 1 {
		t.Fatalf("auto = %d %+v; want RGB levels and a blue gamma below 1", code, adj)
	}
	if _, again := h.autoAdjust(t, "shared/blue.png"); !reflect.DeepEqual(again, adj) {
		t.Fatalf("auto = %+v, then %+v", adj, again)
	}
	if h.fileSHA(t, "shared/blue.png") != before {
		t.Fatal("auto-fix changed the photo")
	}
	if code, adj := h.autoAdjust(t, "shared/a.jpg"); code != http.StatusOK || !adj.IsIdentity() {
		t.Fatalf("auto on black = %d %+v; want nothing", code, adj)
	}

	*h.principal = accessutil.Principal{UserID: h.userID}
	if code, _ := h.autoAdjust(t, "private/c.jpg"); code != http.StatusNotFound {
		t.Fatalf("auto without access = %d, want 404", code)
	}
	if code, _ := h.autoAdjust(t, ""); code != http.StatusBadRequest {
		t.Fatalf("auto with no path = %d, want 400", code)
	}
}

// Paste edits onto 50 photos is one job that gives all 50 the same edit;
// each keeps its original byte for byte and reverts on its own (#4197).
func TestPhotoPasteEdits_FiftyPhotos(t *testing.T) {
	h := newPhotoHarness(t)
	queue := h.deps.JobQueue
	queue.Register(jobutil.RegisterParams{
		Kind: photos.ApplyKind,
		Handler: photos.NewApplyHandler(photos.NewApplyHandlerParams{
			Database: h.database, Storage: h.deps.Storage, Registry: h.deps.VFSRegistry,
			EventBus: h.deps.EventBus, Edits: photos.NewEditStore(),
		}),
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go queue.Run(ctx)

	const count = 50
	sums := map[string]string{}
	var targets []map[string]string
	for i := range count {
		rel := fmt.Sprintf("shared/paste/%02d.jpg", i)
		h.writeJPEG(t, rel)
		sums[rel] = h.fileSHA(t, rel)
		targets = append(targets, map[string]string{"relPath": rel})
	}
	edit := map[string]any{"blacks": 1, "levels": map[string]any{"rgb": map[string]float64{"black": 0, "white": 0.9, "gamma": 1.2}}}
	w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust/batch", adjustBody(t, map[string]any{
		"photos": targets, "mode": "replace", "adjustments": edit,
	}))
	if w.Code != http.StatusAccepted {
		t.Fatalf("paste = %d %s", w.Code, w.Body.String())
	}
	var queued struct {
		JobID int64 `json:"jobId"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &queued)

	deadline := time.Now().Add(60 * time.Second)
	var job jobutil.Job
	for {
		got, err := queue.Get(ctx, jobutil.GetParams{ID: queued.JobID})
		if err != nil {
			t.Fatal(err)
		}
		job = got.Job
		if job.Status != jobutil.StatusPending && job.Status != jobutil.StatusRunning {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("job still %s", job.Status)
		}
		time.Sleep(20 * time.Millisecond)
	}
	if job.Status != jobutil.StatusCompleted || job.Progress != 1 || job.Name != "Edit 50 photos" {
		t.Fatalf("job = %+v", job)
	}

	// The photos all started the same, so the same edit gives each the same
	// bytes; and each original is kept as it was.
	var edited string
	for rel, sum := range sums {
		got := h.fileSHA(t, rel)
		if got == sum {
			t.Fatalf("%s was not edited", rel)
		}
		if edited == "" {
			edited = got
		} else if got != edited {
			t.Fatalf("%s came out different from the others", rel)
		}
		if h.fileSHA(t, photos.OriginalPath(rel)) != sum {
			t.Fatalf("%s's kept original differs from the photo before the paste", rel)
		}
	}
	// A pasted photo records the pasted adjustments as its own (#4656), so
	// its edits can be copied on again.
	if got := h.metadata(t, "shared/paste/00.jpg").EditAdjustments; got == nil || got.Blacks != 1 ||
		got.Levels.RGB == nil || got.Levels.RGB.Gamma != 1.2 {
		t.Fatalf("a pasted photo's editAdjustments = %+v, want the pasted edit", got)
	}

	// Each reverts on its own: one at a time, the rest stay edited.
	for i := range count {
		rel := fmt.Sprintf("shared/paste/%02d.jpg", i)
		if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"`+rel+`"}`); w.Code != http.StatusOK {
			t.Fatalf("revert %s = %d %s", rel, w.Code, w.Body.String())
		}
		if h.fileSHA(t, rel) != sums[rel] {
			t.Fatalf("%s reverted to different bytes than its original", rel)
		}
		if i+1 < count {
			next := fmt.Sprintf("shared/paste/%02d.jpg", i+1)
			if h.fileSHA(t, next) != edited {
				t.Fatalf("reverting %s reverted %s too", rel, next)
			}
		}
	}
}
