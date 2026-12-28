package webdav_test

// cspell:ignore lockinfo lockscope locktype

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// caseIgnoringVFS finds names in any case, as an exFAT drive does, over
// whatever disk the tests run on (#5817).
type caseIgnoringVFS struct {
	*vfs.StorageServiceVFS
}

func (v caseIgnoringVFS) Stat(ctx context.Context, p string) (vfs.FileInfo, error) {
	info, err := v.StorageServiceVFS.Stat(ctx, p)
	if !errors.Is(err, vfs.ErrNotFound) {
		return info, err
	}
	entries, listErr := v.List(ctx, path.Dir(p), &vfs.ListFilter{SkipFolderSizes: true})
	if listErr != nil {
		return info, err
	}
	for _, entry := range entries {
		if name := strings.TrimSuffix(entry.Name, "/"); strings.EqualFold(name, path.Base(p)) {
			return v.StorageServiceVFS.Stat(ctx, path.Join(path.Dir(p), name))
		}
	}
	return info, err
}

func newCaseIgnoringHarness(t *testing.T) *davHarness {
	t.Helper()
	h := newDAVHarness(t)
	id := vfs.FilesNamespace("")
	h.storage.Registry.Unregister(id)
	if err := h.storage.Registry.Register(vfs.Namespace{ID: id}, caseIgnoringVFS{h.storage.Files}); err != nil {
		t.Fatalf("Register: %v", err)
	}
	return h
}

// aliceNames lists the names alice's home really holds, without Quark's own.
func (h *davHarness) aliceNames() []string {
	h.t.Helper()
	entries, err := os.ReadDir(filepath.Join(h.storage.FilesPath, "users", "alice"))
	if err != nil {
		h.t.Fatalf("ReadDir: %v", err)
	}
	names := make([]string, 0, len(entries))
	for _, entry := range entries {
		if !storageutil.IsInternalName(entry.Name()) {
			names = append(names, entry.Name())
		}
	}
	return names
}

func (h *davHarness) trashCount() int {
	h.t.Helper()
	trashed, err := h.storage.Files.ListTrash(context.Background())
	if err != nil {
		h.t.Fatalf("ListTrash: %v", err)
	}
	return len(trashed)
}

func (h *davHarness) moveAlice(from, to, overwrite string) int {
	h.t.Helper()
	headers := map[string]string{"Destination": h.tlsServer.URL + "/dav/files/users/alice/" + to}
	if overwrite != "" {
		headers["Overwrite"] = overwrite
	}
	resp := h.doTLS("MOVE", "/dav/files/users/alice/"+from, "alice", h.aliceRW, nil, headers)
	resp.Body.Close()
	return resp.StatusCode
}

func TestWebDAVCaseOnlyRenameOnADriveThatIgnoresCase(t *testing.T) {
	h := newCaseIgnoringHarness(t)
	ctx := context.Background()
	if err := h.storage.Files.MkdirAll(ctx, "users/alice/projects"); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	testkit.WriteFile(t, h.storage.FilesPath, "users/alice/notes.txt", []byte("hi"))

	// Each step renames what the one before it left.
	steps := []struct{ overwrite, folder, newFolder, file, newFile string }{
		{"T", "projects", "Projects", "notes.txt", "Notes.txt"},
		{"F", "Projects", "PROJECTS", "Notes.txt", "NOTES.txt"},
		{"", "PROJECTS", "projects", "NOTES.txt", "notes.txt"},
	}
	for _, s := range steps {
		if got := h.moveAlice(s.folder, s.newFolder, s.overwrite); got != http.StatusCreated {
			t.Errorf("Overwrite %q: folder MOVE status = %d, want 201", s.overwrite, got)
		}
		if got := h.moveAlice(s.file, s.newFile, s.overwrite); got != http.StatusCreated {
			t.Errorf("Overwrite %q: file MOVE status = %d, want 201", s.overwrite, got)
		}
		names := h.aliceNames()
		if len(names) != 2 || !slices.Contains(names, s.newFolder) || !slices.Contains(names, s.newFile) {
			t.Errorf("Overwrite %q: names = %v, want %s and %s", s.overwrite, names, s.newFolder, s.newFile)
		}
	}
	if n := h.trashCount(); n != 0 {
		t.Errorf("trash holds %d items, want none", n)
	}

	// Asked for by another spelling, the folder already has the new name.
	if got := h.moveAlice("PROJECTS", "projects", "T"); got != http.StatusForbidden {
		t.Errorf("MOVE onto its own name status = %d, want 403", got)
	}
	if n := h.trashCount(); n != 0 {
		t.Errorf("trash holds %d items after MOVE onto its own name, want none", n)
	}
}

func TestWebDAVCaseCollisionOnADriveThatIgnoresCase(t *testing.T) {
	h := newCaseIgnoringHarness(t)
	if err := h.storage.Files.MkdirAll(context.Background(), "users/alice/Projects"); err != nil {
		t.Fatalf("MkdirAll: %v", err)
	}
	const lockBody = `<?xml version="1.0"?><D:lockinfo xmlns:D="DAV:"><D:lockscope><D:exclusive/></D:lockscope>` +
		`<D:locktype><D:write/></D:locktype></D:lockinfo>`
	for _, tc := range []struct{ method, body string }{{"MKCOL", ""}, {"LOCK", lockBody}} {
		resp := h.doTLS(tc.method, "/dav/files/users/alice/projects", "alice", h.aliceRW, strings.NewReader(tc.body), nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusConflict {
			t.Errorf("%s case collision status = %d, want 409", tc.method, resp.StatusCode)
		}
	}
}

func TestWebDAVCaseOnlyRenameReplacesASeparateFolder(t *testing.T) {
	h := newDAVHarness(t)
	home := filepath.Join(h.storage.FilesPath, "users", "alice")
	if err := os.Mkdir(filepath.Join(home, "projects"), 0o755); err != nil {
		t.Fatalf("Mkdir: %v", err)
	}
	if err := os.Mkdir(filepath.Join(home, "Projects"), 0o755); errors.Is(err, os.ErrExist) {
		t.Skip("this disk ignores case, so the two folders cannot both exist")
	} else if err != nil {
		t.Fatalf("Mkdir: %v", err)
	}
	if got := h.moveAlice("projects", "Projects", "F"); got != http.StatusPreconditionFailed {
		t.Errorf("Overwrite F status = %d, want 412", got)
	}
	if got := h.moveAlice("projects", "Projects", "T"); got != http.StatusNoContent {
		t.Errorf("Overwrite T status = %d, want 204", got)
	}
	if names := h.aliceNames(); !slices.Equal(names, []string{"Projects"}) {
		t.Errorf("names = %v, want [Projects]", names)
	}
	if n := h.trashCount(); n != 1 {
		t.Errorf("trash holds %d items, want the replaced folder", n)
	}
}
