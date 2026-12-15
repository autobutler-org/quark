package photos_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

func hashOf(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

func (h photoHarness) storeContentHash(t *testing.T, rel, hash string) {
	t.Helper()
	if err := h.database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
		RelPath:     rel,
		ContentHash: sql.NullString{String: hash, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
}

// knownHashes asks which of hashes the Quark holds and returns the answer.
func (h photoHarness) knownHashes(t *testing.T, hashes ...string) []string {
	t.Helper()
	body, err := json.Marshal(map[string]any{"hashes": append([]string{}, hashes...)})
	if err != nil {
		t.Fatal(err)
	}
	w := h.do(http.MethodPost, "/api/v0/photos/known-hashes", string(body))
	if w.Code != http.StatusOK {
		t.Fatalf("known-hashes = %d: %s", w.Code, w.Body.String())
	}
	var decoded struct {
		Known []string `json:"known"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &decoded); err != nil {
		t.Fatalf("decode %s: %v", w.Body.String(), err)
	}
	if decoded.Known == nil {
		t.Fatalf("known is null, want a list: %s", w.Body.String())
	}
	return decoded.Known
}

// Phone backup asks which photos it can skip (#4161). The Quark answers with
// the hashes it holds a readable copy of, and nothing about anyone else's.
func TestKnownHashes_AnswersOnlyForPhotosTheAccountCanRead(t *testing.T) {
	h := newPhotoHarness(t)
	shared, private, unknown := hashOf("shared"), hashOf("private"), hashOf("unknown")
	h.storeContentHash(t, "shared/a.jpg", shared)
	h.storeContentHash(t, "private/c.jpg", private)

	if got, want := h.knownHashes(t, shared, unknown, private), []string{shared, private}; !reflect.DeepEqual(got, want) {
		t.Errorf("admin known = %v, want %v", got, want)
	}
	if got := h.knownHashes(t); len(got) != 0 {
		t.Errorf("known for no hashes = %v, want none", got)
	}

	*h.principal = accessutil.Principal{UserID: h.userID}
	if got := h.knownHashes(t, shared, unknown, private); len(got) != 0 {
		t.Errorf("known with no access = %v, want none", got)
	}
	h.grant(t, "shared", accessutil.Read)
	if got, want := h.knownHashes(t, shared, unknown, private), []string{shared}; !reflect.DeepEqual(got, want) {
		t.Errorf("known with a read share = %v, want %v", got, want)
	}
}

// A photo deleted outside Quark still has its hash row. It is not a copy the
// Quark holds, so it is not known, and its row goes.
func TestKnownHashes_LeavesOutAPhotoThatIsGone(t *testing.T) {
	h := newPhotoHarness(t)
	gone := hashOf("gone")
	h.storeContentHash(t, "shared/a.jpg", gone)
	if got, want := h.knownHashes(t, gone), []string{gone}; !reflect.DeepEqual(got, want) {
		t.Fatalf("known = %v, want %v", got, want)
	}

	if err := os.Remove(filepath.Join(h.filesDir, "shared", "a.jpg")); err != nil {
		t.Fatal(err)
	}
	if got := h.knownHashes(t, gone); len(got) != 0 {
		t.Errorf("known after the file is gone = %v, want none", got)
	}
	rows, err := h.database.Queries.ListPhotosByContentHash(context.Background(), sql.NullString{String: gone, Valid: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != 0 {
		t.Errorf("the missing photo kept %d hash row(s), want 0", len(rows))
	}
}

func TestKnownHashes_RejectsABadRequest(t *testing.T) {
	h := newPhotoHarness(t)
	valid := hashOf("photo")
	quoted := func(hashes ...string) string {
		body, err := json.Marshal(map[string]any{"hashes": hashes})
		if err != nil {
			t.Fatal(err)
		}
		return string(body)
	}
	tooMany := make([]string, 1001)
	for i := range tooMany {
		tooMany[i] = valid
	}

	for name, body := range map[string]string{
		"more than 1000": quoted(tooMany...),
		"uppercase hex":  quoted(strings.ToUpper(valid)),
		"too short":      quoted(valid[:63]),
		"not hex":        quoted(strings.Repeat("z", 64)),
		"not a list":     `{"hashes":"` + valid + `"}`,
		"not json":       `hashes`,
		"no hashes key":  `{}`,
	} {
		t.Run(name, func(t *testing.T) {
			if w := h.do(http.MethodPost, "/api/v0/photos/known-hashes", body); w.Code != http.StatusBadRequest {
				t.Errorf("returned %d, want %d: %s", w.Code, http.StatusBadRequest, w.Body.String())
			}
		})
	}

	if w := h.do(http.MethodPost, "/api/v0/photos/known-hashes", quoted(tooMany[:1000]...)); w.Code != http.StatusOK {
		t.Errorf("1000 hashes returned %d, want %d: %s", w.Code, http.StatusOK, w.Body.String())
	}
}

func TestKnownHashes_VideosAccessTrashAndRemoval(t *testing.T) {
	h := newPhotoHarness(t)
	h.grant(t, "shared", accessutil.Read)
	sharedVid := hashOf("shared-video")
	privateVid := hashOf("private-video")
	goneVid := hashOf("gone-video")

	for _, rel := range []string{"shared/clip.mp4", "private/secret.mp4", "shared/gone.mp4"} {
		full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("mp4-bytes"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	for rel, sum := range map[string]string{
		"shared/clip.mp4":    sharedVid,
		"private/secret.mp4": privateVid,
		"shared/gone.mp4":    goneVid,
	} {
		if err := photos.StoreContentHash(photos.StoreContentHashParams{
			Ctx: context.Background(), Queries: h.database.Queries,
			RelPath: rel, ContentHash: sum,
		}); err != nil {
			t.Fatal(err)
		}
	}

	// Admin sees all three videos.
	if got, want := h.knownHashes(t, sharedVid, privateVid, goneVid), []string{sharedVid, privateVid, goneVid}; !reflect.DeepEqual(got, want) {
		t.Fatalf("admin known = %v, want %v", got, want)
	}

	// Member with read only on shared/ sees only shared videos.
	*h.principal = accessutil.Principal{UserID: h.userID}
	if got, want := h.knownHashes(t, sharedVid, privateVid, goneVid), []string{sharedVid, goneVid}; !reflect.DeepEqual(got, want) {
		t.Fatalf("member known = %v, want %v", got, want)
	}

	// Deleting shared/gone.mp4 outside Quark drops its hash from known-hashes.
	if err := os.Remove(filepath.Join(h.filesDir, "shared", "gone.mp4")); err != nil {
		t.Fatal(err)
	}
	if got, want := h.knownHashes(t, sharedVid, goneVid), []string{sharedVid}; !reflect.DeepEqual(got, want) {
		t.Fatalf("after remove known = %v, want %v", got, want)
	}

	// Trashing shared/clip.mp4 stops returning its hash.
	trashed, trashErr := trash.Trash(trash.TrashParams{
		Device: trash.Device{Registry: h.deps.VFSRegistry},
		Paths:  []string{"shared/clip.mp4"},
	})
	if err := trash.FinishDelete(trash.FinishDeleteParams{
		Database:  h.database,
		EventBus:  h.deps.EventBus,
		FilePaths: []string{"shared/clip.mp4"},
		Trashed:   trashed,
		TrashErr:  trashErr,
	}); err != nil {
		t.Fatal(err)
	}
	if got := h.knownHashes(t, sharedVid); len(got) != 0 {
		t.Errorf("after trash known = %v, want none", got)
	}
}
