package v0_photos_test

import (
	"context"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photopresetutil"
)

type presetJSON struct {
	ID          string             `json:"id"`
	Name        string             `json:"name"`
	Adjustments map[string]float64 `json:"adjustments"`
}

// signIn makes the harness's caller the account username, with a home.
func (h photoHarness) signIn(t *testing.T, username string) {
	t.Helper()
	*h.username = username
	if err := os.MkdirAll(filepath.Join(h.filesDir, "users", username), 0o755); err != nil {
		t.Fatal(err)
	}
}

func (h photoHarness) presets(t *testing.T) []presetJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/presets", "")
	if w.Code != http.StatusOK {
		t.Fatalf("list presets = %d %s", w.Code, w.Body.String())
	}
	var body struct {
		Presets []presetJSON `json:"presets"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	return body.Presets
}

// A preset saved by one client is listed for its account on every client and
// never for another account, and renames and deletes go through the same file.
func TestPhotoPresets_PerAccount(t *testing.T) {
	h := newPhotoHarness(t)
	h.signIn(t, "ada")

	w := h.do(http.MethodPost, "/api/v0/photos/presets", adjustBody(t, map[string]any{
		"name": "Warm", "adjustments": map[string]any{"shadows": 0.3, "tint": 0.1},
	}))
	if w.Code != http.StatusCreated {
		t.Fatalf("create = %d %s", w.Code, w.Body.String())
	}
	var created presetJSON
	_ = json.Unmarshal(w.Body.Bytes(), &created)
	if listed := h.presets(t); len(listed) != 1 || listed[0].ID != created.ID || listed[0].Adjustments["shadows"] != 0.3 {
		t.Fatalf("ada's presets = %+v", listed)
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/presets", adjustBody(t, map[string]any{
		"name": "warm", "adjustments": map[string]any{"tint": 0.5},
	})); w.Code != http.StatusConflict {
		t.Fatalf("a taken name = %d, want 409", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/presets", adjustBody(t, map[string]any{"name": "Plain"})); w.Code != http.StatusBadRequest {
		t.Fatalf("a preset that changes nothing = %d, want 400", w.Code)
	}

	h.signIn(t, "bob")
	if listed := h.presets(t); len(listed) != 0 {
		t.Fatalf("bob sees %+v, want none", listed)
	}
	if w := h.do(http.MethodDelete, "/api/v0/photos/presets/"+created.ID, ""); w.Code != http.StatusNotFound {
		t.Fatalf("bob deleting ada's preset = %d, want 404", w.Code)
	}

	h.signIn(t, "ada")
	w = h.do(http.MethodPatch, "/api/v0/photos/presets/"+created.ID, `{"name":"Golden"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("rename = %d %s", w.Code, w.Body.String())
	}
	if listed := h.presets(t); listed[0].Name != "Golden" {
		t.Fatalf("after rename = %+v", listed)
	}
	if w := h.do(http.MethodDelete, "/api/v0/photos/presets/"+created.ID, ""); w.Code != http.StatusNoContent {
		t.Fatalf("delete = %d %s", w.Code, w.Body.String())
	}
	if listed := h.presets(t); len(listed) != 0 {
		t.Fatalf("after delete = %+v", listed)
	}

	*h.username = ""
	if w := h.do(http.MethodGet, "/api/v0/photos/presets", ""); w.Code != http.StatusForbidden {
		t.Fatalf("no account = %d, want 403", w.Code)
	}
}

// Apply runs as one job: every photo is edited, each keeps its original's
// SHA-256 for revert, and the job reaches completed at progress 1.
func TestPhotoPresets_ApplyToSelection(t *testing.T) {
	h := newPhotoHarness(t)
	queue := h.deps.JobQueue()
	queue.Register(jobutil.RegisterParams{
		Kind: photopresetutil.ApplyKind,
		Handler: photopresetutil.NewApplyHandler(photopresetutil.NewApplyHandlerParams{
			Database: h.database, Storage: h.deps.StorageService(), Registry: h.deps.VFSRegistry(),
			EventBus: h.deps.EventBus(), Edits: photoeditutil.NewStore(),
		}),
	})
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go queue.Run(ctx)

	paths := []string{"shared/a.jpg", "shared/sub/b.jpg"}
	sums := map[string]string{}
	photos := []map[string]string{}
	for _, p := range paths {
		sums[p] = h.fileSHA(t, p)
		photos = append(photos, map[string]string{"relPath": p})
	}
	w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust/batch", adjustBody(t, map[string]any{
		"photos": photos, "mode": "replace", "presetName": "Lift", "adjustments": map[string]any{"blacks": 1},
	}))
	if w.Code != http.StatusAccepted {
		t.Fatalf("apply = %d %s", w.Code, w.Body.String())
	}
	var queued struct {
		JobID int64 `json:"jobId"`
	}
	_ = json.Unmarshal(w.Body.Bytes(), &queued)

	deadline := time.Now().Add(20 * time.Second)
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
	if job.Status != jobutil.StatusCompleted || job.Progress != 1 || job.Name != `Apply "Lift" to 2 photos` {
		t.Fatalf("job = %+v", job)
	}
	for _, p := range paths {
		if h.fileSHA(t, p) == sums[p] {
			t.Fatalf("%s was not edited", p)
		}
	}
	// Each reverts on its own.
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/revert", `{"relPath":"shared/a.jpg"}`); w.Code != http.StatusOK {
		t.Fatalf("revert = %d %s", w.Code, w.Body.String())
	}
	if h.fileSHA(t, "shared/a.jpg") != sums["shared/a.jpg"] {
		t.Fatal("the reverted photo's SHA-256 differs from the original's")
	}
	if h.fileSHA(t, "shared/sub/b.jpg") == sums["shared/sub/b.jpg"] {
		t.Fatal("reverting one photo reverted the other")
	}
}

func TestPhotoPresets_ApplyRefusals(t *testing.T) {
	h := newPhotoHarness(t)
	lift := map[string]any{"blacks": 1}
	one := []map[string]string{{"relPath": "shared/a.jpg"}}
	for _, tc := range []struct {
		name string
		body map[string]any
		want int
	}{
		{"no photos", map[string]any{"photos": []any{}, "mode": "replace", "adjustments": lift}, http.StatusBadRequest},
		{"bad mode", map[string]any{"photos": one, "mode": "over", "adjustments": lift}, http.StatusBadRequest},
		{"nothing to apply", map[string]any{"photos": one, "mode": "replace"}, http.StatusBadRequest},
	} {
		if w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust/batch", adjustBody(t, tc.body)); w.Code != tc.want {
			t.Errorf("%s = %d %s, want %d", tc.name, w.Code, w.Body.String(), tc.want)
		}
	}

	// Read only on shared: a save over is refused before anything is queued,
	// and a photo they cannot see at all is 404.
	h.grant(t, "shared", accessutil.Read)
	*h.principal = accessutil.Principal{UserID: h.userID}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust/batch", adjustBody(t, map[string]any{
		"photos": one, "mode": "replace", "adjustments": lift,
	})); w.Code != http.StatusForbidden {
		t.Fatalf("read-only save over = %d, want 403", w.Code)
	}
	if w := h.do(http.MethodPost, "/api/v0/photos/edit/adjust/batch", adjustBody(t, map[string]any{
		"photos": []map[string]string{{"relPath": "private/c.jpg"}}, "mode": "copy", "adjustments": lift,
	})); w.Code != http.StatusNotFound {
		t.Fatalf("unreadable photo = %d, want 404", w.Code)
	}
}
