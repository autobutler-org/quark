package files_test

import (
	"bytes"
	"encoding/json"
	"fmt"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/gin-gonic/gin"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
)

func baseOf(content string) string {
	return sha256Hex([]byte(content))
}

// saveFrom uploads content over docs/name as an edit of the copy base.
func saveFrom(t *testing.T, target uploadTarget, engine *gin.Engine, name, base, content string) *httptest.ResponseRecorder {
	t.Helper()
	return uploadFile(t, engine, target.on("/api/v0/files/upload/docs?overwrite=true&baseSha256="+base), name, content)
}

// seedDocs puts one file in docs through the upload endpoint.
func seedDocs(t *testing.T, target uploadTarget, engine *gin.Engine, name, content string) {
	t.Helper()
	if w := uploadFile(t, engine, target.on("/api/v0/files/upload/docs"), name, content); w.Code != http.StatusOK {
		t.Fatalf("seed %s returned %d: %s", name, w.Code, w.Body.String())
	}
}

// assertRefusedSave checks a 412 carries a message and reports nothing landed.
func assertRefusedSave(t *testing.T, w *httptest.ResponseRecorder) {
	t.Helper()
	if w.Code != http.StatusPreconditionFailed {
		t.Fatalf("save returned %d, want 412: %s", w.Code, w.Body.String())
	}
	var body struct {
		Error  string   `json:"error"`
		Landed []string `json:"landed"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(body.Error, "changed or removed") || len(body.Landed) != 0 {
		t.Errorf("412 body = %s, want a readable message and nothing landed", w.Body.String())
	}
}

// A save that names the copy it started from replaces that copy and no other
// (#5388), on every device and for versioned and plain files alike.
func TestSaveFromACopy(t *testing.T) {
	t.Parallel()
	for _, target := range uploadTargets {
		for _, name := range []string{"notes.qdoc", "notes.txt"} {
			t.Run(target.name+"/"+name, func(t *testing.T) {
				t.Parallel()
				e, filesDir := target.engine(t)
				file := filepath.Join(filesDir, "docs", name)
				seedDocs(t, target, e, name, "first")

				assertRefusedSave(t, saveFrom(t, target, e, name, baseOf("another copy"), "stale"))
				assertContent(t, file, "first")
				if got := snapshotsOf(t, filesDir, "docs", name); len(got) != 0 {
					t.Errorf("a refused save left snapshots %q", got)
				}

				if w := saveFrom(t, target, e, name, baseOf("first"), "second"); w.Code != http.StatusOK {
					t.Fatalf("matching save returned %d: %s", w.Code, w.Body.String())
				}
				if w := saveFrom(t, target, e, name, strings.ToUpper(baseOf("second")), "third"); w.Code != http.StatusOK {
					t.Fatalf("matching save in uppercase returned %d: %s", w.Code, w.Body.String())
				}
				assertContent(t, file, "third")

				if w := uploadFile(t, e, target.on("/api/v0/files/upload/docs?overwrite=true"), name, "fourth"); w.Code != http.StatusOK {
					t.Fatalf("save without baseSha256 returned %d: %s", w.Code, w.Body.String())
				}
				assertContent(t, file, "fourth")
			})
		}
	}
}

// A save of a deleted file is refused and brings back neither the file nor
// its folder.
func TestSaveFromACopyOfADeletedFile(t *testing.T) {
	t.Parallel()
	for _, target := range uploadTargets {
		t.Run(target.name, func(t *testing.T) {
			t.Parallel()
			e, filesDir := target.engine(t)
			seedDocs(t, target, e, "notes.qdoc", "first")
			docs := filepath.Join(filesDir, "docs")
			if err := os.Remove(filepath.Join(docs, "notes.qdoc")); err != nil {
				t.Fatal(err)
			}
			assertRefusedSave(t, saveFrom(t, target, e, "notes.qdoc", baseOf("first"), "second"))
			assertAbsent(t, filepath.Join(docs, "notes.qdoc"))

			if err := os.RemoveAll(docs); err != nil {
				t.Fatal(err)
			}
			assertRefusedSave(t, saveFrom(t, target, e, "notes.qdoc", baseOf("first"), "second"))
			assertAbsent(t, docs)
		})
	}
}

// Only a save that lands is announced.
func TestRefusedSavePublishesNothing(t *testing.T) {
	t.Parallel()
	deps, _ := newStorageVFSDeps(t)
	e := newEngineForDeps(deps)
	seedDocs(t, uploadTargets[0], e, "notes.qdoc", "first")
	events, unsubscribe := deps.EventBus.Subscribe(t.Name())
	defer unsubscribe()

	assertRefusedSave(t, saveFrom(t, uploadTargets[0], e, "notes.qdoc", baseOf("other"), "stale"))
	if len(events) != 0 {
		t.Errorf("a refused save published %+v", <-events)
	}
	if w := saveFrom(t, uploadTargets[0], e, "notes.qdoc", baseOf("first"), "second"); w.Code != http.StatusOK {
		t.Fatalf("matching save returned %d: %s", w.Code, w.Body.String())
	}
	if event := <-events; event.Kind != eventbus.EventUpload {
		t.Errorf("a save published %+v, want an upload", event)
	}
}

// A value that is no SHA-256, or one sent without overwrite, is a 400.
func TestSaveFromACopyRefusesMisuse(t *testing.T) {
	t.Parallel()
	e, filesDir := newStorageVFSTestEngine(t)
	seedDocs(t, uploadTargets[0], e, "notes.qdoc", "first")
	base := baseOf("first")
	for name, query := range map[string]string{
		"empty":             "overwrite=true&baseSha256=",
		"short":             "overwrite=true&baseSha256=" + base[:62],
		"long":              "overwrite=true&baseSha256=" + base + "00",
		"not hex":           "overwrite=true&baseSha256=" + strings.Repeat("g", 64),
		"without overwrite": "baseSha256=" + base,
		"with keepBoth":     "keepBoth=true&baseSha256=" + base,
	} {
		t.Run(name, func(t *testing.T) {
			if w := uploadFile(t, e, "/api/v0/files/upload/docs?"+query, "notes.qdoc", "second"); w.Code != http.StatusBadRequest {
				t.Errorf("returned %d, want 400: %s", w.Code, w.Body.String())
			}
			assertContent(t, filepath.Join(filesDir, "docs", "notes.qdoc"), "first")
		})
	}
}

// One hash describes one file, so a second part is a 400 and neither lands.
func TestSaveFromACopyTakesOneFile(t *testing.T) {
	t.Parallel()
	e, filesDir := newStorageVFSTestEngine(t)
	seedDocs(t, uploadTargets[0], e, "a.txt", "first")
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	for _, name := range []string{"a.txt", "b.txt"} {
		part, err := mw.CreateFormFile("files", name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := part.Write([]byte("second")); err != nil {
			t.Fatal(err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	w := doRequest(e, http.MethodPost, "/api/v0/files/upload/docs?overwrite=true&baseSha256="+baseOf("first"), &body, mw.FormDataContentType())
	if w.Code != http.StatusBadRequest {
		t.Fatalf("returned %d, want 400: %s", w.Code, w.Body.String())
	}
	assertContent(t, filepath.Join(filesDir, "docs", "a.txt"), "first")
	assertAbsent(t, filepath.Join(filesDir, "docs", "b.txt"))
}

// Of the saves racing from one copy exactly one lands; the rest are 412s.
func TestConcurrentSavesFromOneCopy(t *testing.T) {
	t.Parallel()
	const rounds, racers = 10, 4
	for _, target := range uploadTargets {
		for _, name := range []string{"notes.qdoc", "notes.txt"} {
			t.Run(target.name+"/"+name, func(t *testing.T) {
				t.Parallel()
				e, filesDir := target.engine(t)
				current := "start"
				seedDocs(t, target, e, name, current)
				for round := range rounds {
					codes := make([]int, racers)
					var wg sync.WaitGroup
					for i := range racers {
						wg.Go(func() {
							codes[i] = saveFrom(t, target, e, name, baseOf(current), fmt.Sprintf("round %d racer %d", round, i)).Code
						})
					}
					wg.Wait()
					winner := slices.Index(codes, http.StatusOK)
					slices.Sort(codes)
					if want := []int{200, 412, 412, 412}; !slices.Equal(codes, want) {
						t.Fatalf("round %d answered %v, want %v", round, codes, want)
					}
					current = fmt.Sprintf("round %d racer %d", round, winner)
					assertContent(t, filepath.Join(filesDir, "docs", name), current)
				}
			})
		}
	}
}
