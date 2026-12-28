package files_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/indexutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

func hashOfText(content string) string {
	sum := sha256.Sum256([]byte(content))
	return hex.EncodeToString(sum[:])
}

// knownHarness is the files router over a real directory, signed in as bob,
// with the index and hashing pass the server runs in the background.
type knownHarness struct {
	accessHarness
	registry vfs.Registry
	index    *indexutil.FileIndex
}

func newKnownHarness(t *testing.T) knownHarness {
	t.Helper()
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(&fakeDetector{mountPoint: mountPoint})
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: "files"}, vfs.NewStorageServiceVFS(svc, "files")); err != nil {
		t.Fatal(err)
	}
	database := dbtest.NewDB(t)
	user := testkit.CreateUser(t, database, "bob")
	principal := &accessutil.Principal{UserID: user.ID}
	background := &sync.WaitGroup{}
	t.Cleanup(background.Wait)
	engine := testkit.NewTestEngine(
		testkit.WithUser(user.ID, "bob"),
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *principal }),
		testkit.WithRouter(files.NewRouter(files.Deps{
			Background: background, Database: database, EventBus: eventbus.New(), Storage: svc,
			UploadSessions: newTestSessionStore(mountPoint), VFSRegistry: registry,
		})),
	)
	h := knownHarness{
		accessHarness: accessHarness{engine: engine, filesDir: filesDir, database: database, userID: user.ID, principal: principal},
		registry:      registry,
		index:         indexutil.NewFileIndex(database),
	}
	h.grant(t, "users/bob", accessutil.Owner)
	return h
}

// write puts a file on disk behind Quark's back, last changed an hour ago.
func (h knownHarness) write(t *testing.T, rel, content string) {
	t.Helper()
	full := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
	hourAgo := time.Now().Add(-time.Hour)
	if err := os.Chtimes(full, hourAgo, hourAgo); err != nil {
		t.Fatal(err)
	}
}

// pass walks the drive and hashes what is not hashed.
func (h knownHarness) pass(t *testing.T) files.HashFilesResult {
	t.Helper()
	h.index.Build(context.Background(), h.registry)
	res, err := files.HashFiles(h.params(context.Background()))
	if err != nil {
		t.Fatal(err)
	}
	return res
}

func (h knownHarness) params(ctx context.Context) files.HashFilesParams {
	return files.HashFilesParams{Ctx: ctx, Queries: h.database.Queries, Registry: h.registry, Index: h.index}
}

func (h knownHarness) known(t *testing.T, hashes ...string) []files.KnownFile {
	t.Helper()
	w := testkit.DoJSON(h.engine, http.MethodPost, "/api/v1/files/known-hashes", map[string]any{"hashes": append([]string{}, hashes...)})
	if w.Code != http.StatusOK {
		t.Fatalf("known-hashes = %d: %s", w.Code, w.Body.String())
	}
	var got struct {
		Known []files.KnownFile `json:"known"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.Known == nil {
		t.Fatalf("known is null, want a list: %s", w.Body.String())
	}
	return got.Known
}

func (h knownHarness) expectKnown(t *testing.T, content, wantPath string, wantInHome bool) {
	t.Helper()
	want := []files.KnownFile{{Hash: hashOfText(content), Path: wantPath, InHome: wantInHome}}
	if got := h.known(t, hashOfText(content)); !slices.Equal(got, want) {
		t.Errorf("known(%q) = %+v, want %+v", content, got, want)
	}
}

func (h knownHarness) expectUnknown(t *testing.T, content string) {
	t.Helper()
	if got := h.known(t, hashOfText(content)); len(got) != 0 {
		t.Errorf("known(%q) = %+v, want none", content, got)
	}
}

func TestKnownFiles_SaysWhereAReadableFileIs(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	h.grant(t, "groups/family", accessutil.Read)
	h.write(t, "users/bob/tax.pdf", "tax")
	h.write(t, "groups/family/recipe.pdf", "recipe")
	h.write(t, "users/ann/diary.pdf", "diary")
	// Ann's folder sorts first and cannot be read; the family's can, but bob's
	// own copy is the one folder backup can count on.
	h.write(t, "users/ann/both.txt", "both")
	h.write(t, "groups/family/both.txt", "both")
	h.write(t, "users/bob/z/both.txt", "both")
	h.write(t, "users/bob/clip.mp4", "clip")
	if res := h.pass(t); res.Hashed != 7 || res.Failed != 0 {
		t.Fatalf("pass = %+v, want 7 hashed", res)
	}

	got := h.known(t, hashOfText("recipe"), hashOfText("diary"), hashOfText("tax"), hashOfText("nowhere"), hashOfText("tax"))
	want := []files.KnownFile{
		{Hash: hashOfText("recipe"), Path: "groups/family/recipe.pdf"},
		{Hash: hashOfText("tax"), Path: "users/bob/tax.pdf", InHome: true},
	}
	if !slices.Equal(got, want) {
		t.Errorf("known = %+v, want %+v", got, want)
	}
	h.expectKnown(t, "both", "users/bob/z/both.txt", true)
	h.expectKnown(t, "clip", "users/bob/clip.mp4", true)

	h.as(accessutil.Principal{UserID: h.userID, IsAdmin: true})
	h.expectKnown(t, "diary", "users/ann/diary.pdf", false)
	h.as(accessutil.Principal{})
	h.expectUnknown(t, "tax")
}

func TestKnownFiles_ALinkOutOfTheHomeIsNotInIt(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	h.grant(t, "groups/family", accessutil.Read)
	h.write(t, "groups/family/recipe.pdf", "recipe")
	if err := os.MkdirAll(filepath.Join(h.filesDir, "users/bob"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(h.filesDir, "groups/family"), filepath.Join(h.filesDir, "users/bob/family")); err != nil {
		t.Fatal(err)
	}
	inHome, err := accessutil.HomeCheck(storageutil.NewStorageService(&fakeDetector{mountPoint: filepath.Join(h.filesDir, "../../..")}), "bob")
	if err != nil {
		t.Fatal(err)
	}
	for p, want := range map[string]bool{
		"users/bob/new.pdf": true, "/users/bob//new.pdf": true, "users/bob/family/recipe.pdf": false,
		"users/bob": false, "users/bobby/a.pdf": false, "groups/family/recipe.pdf": false,
	} {
		if got := inHome("", p); got != want {
			t.Errorf("inHome(%q) = %v, want %v", p, got, want)
		}
	}
	if inHome("USB-1", "users/bob/new.pdf") {
		t.Error("a folder on another drive counted as the home")
	}
}

func TestKnownFiles_TrashMoveAndRemoval(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	h.write(t, "users/bob/old/a.pdf", "a")
	h.write(t, "users/bob/old/sub/b.pdf", "b")
	h.write(t, "users/bob/older.pdf", "older")
	h.write(t, "users/bob/gone.pdf", "gone")
	h.pass(t)

	if w := h.move("users/bob/old", "users/bob/new"); w.Code != http.StatusOK {
		t.Fatalf("move = %d: %s", w.Code, w.Body.String())
	}
	h.expectKnown(t, "a", "users/bob/new/a.pdf", true)
	h.expectKnown(t, "b", "users/bob/new/sub/b.pdf", true)
	h.expectKnown(t, "older", "users/bob/older.pdf", true)

	if w := h.del("users/bob", "new"); w.Code != http.StatusOK {
		t.Fatalf("delete = %d: %s", w.Code, w.Body.String())
	}
	h.expectUnknown(t, "a")
	h.expectUnknown(t, "b")
	h.as(accessutil.Principal{UserID: h.userID, IsAdmin: true})
	h.expectUnknown(t, "a")
	h.pass(t)
	h.expectUnknown(t, "a")

	if err := os.Remove(filepath.Join(h.filesDir, "users/bob/gone.pdf")); err != nil {
		t.Fatal(err)
	}
	h.expectUnknown(t, "gone")
	h.index.Build(context.Background(), h.registry)
	if n, err := h.database.Queries.DeleteOrphanFileHashes(context.Background(), ""); err != nil || n != 1 {
		t.Errorf("orphans dropped = %d, %v; want only gone.pdf's", n, err)
	}
	h.expectKnown(t, "older", "users/bob/older.pdf", true)
}

func TestKnownFiles_AChangedFileIsHashedAgain(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	h.write(t, "users/bob/letter.txt", "first")
	h.pass(t)
	h.expectKnown(t, "first", "users/bob/letter.txt", true)

	// The same length, so only the modified time tells them apart.
	full := filepath.Join(h.filesDir, "users/bob/letter.txt")
	if err := os.WriteFile(full, []byte("other"), 0o644); err != nil {
		t.Fatal(err)
	}
	h.expectUnknown(t, "first")
	h.expectUnknown(t, "other")

	// Just written: left until it settles.
	if res := h.pass(t); res.Deferred != 1 || res.Hashed != 0 {
		t.Errorf("pass over a fresh file = %+v, want it deferred", res)
	}
	h.index.Build(context.Background(), h.registry)
	params := h.params(context.Background())
	params.Now = func() time.Time { return time.Now().Add(time.Hour) }
	if res, err := files.HashFiles(params); err != nil || res.Hashed != 1 {
		t.Errorf("pass once settled = %+v, %v; want 1 hashed", res, err)
	}
	h.expectKnown(t, "other", "users/bob/letter.txt", true)
}

func TestKnownFiles_UploadsAreKnownAtOnce(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	if w := h.upload(t, "users/bob", "direct.pdf", false); w.Code != http.StatusOK {
		t.Fatalf("upload = %d: %s", w.Code, w.Body.String())
	}
	h.expectKnown(t, "content of direct.pdf", "users/bob/direct.pdf", true)

	opened := openSession(t, h.engine, map[string]any{
		"rootDir": "users/bob", "fileName": "session.pdf", "totalSize": 4, "sha256": hashOfText("abcd"),
	})
	if w := putChunk(t, h.engine, decodeSession(t, opened).SessionID, 0, 3, 4, []byte("abcd")); w.Code != http.StatusOK {
		t.Fatalf("chunk = %d: %s", w.Code, w.Body.String())
	}
	h.expectKnown(t, "abcd", "users/bob/session.pdf", true)
	h.index.Build(context.Background(), h.registry)
	params := h.params(context.Background())
	params.Now = func() time.Time { return time.Now().Add(time.Hour) }
	if res, err := files.HashFiles(params); err != nil || res != (files.HashFilesResult{}) {
		t.Errorf("pass after uploads = %+v, %v; want nothing left to read", res, err)
	}
}

// The photo library must not notice documents, and photo_hashes answers for
// photos without a second read.
func TestKnownFiles_PhotosStayInTheirOwnTable(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	ctx := context.Background()
	h.write(t, "users/bob/pic.jpg", "pic")
	h.write(t, "users/bob/notes.txt", "notes")
	fsys, err := vfs.FilesFS(h.registry, "")
	if err != nil {
		t.Fatal(err)
	}
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx: ctx, Queries: h.database.Queries, FS: fsys, RelPath: "users/bob/pic.jpg", ContentHash: hashOfText("pic"),
	}); err != nil {
		t.Fatal(err)
	}
	if res := h.pass(t); res.Hashed != 1 {
		t.Errorf("pass = %+v, want only the document read", res)
	}
	h.expectKnown(t, "pic", "users/bob/pic.jpg", true)
	h.expectKnown(t, "notes", "users/bob/notes.txt", true)

	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	got, err := photos.CheckBackupHashes(photos.CheckBackupHashesParams{
		Ctx: ctx, Queries: h.database.Queries, Access: system.Access,
		Hashes: []string{hashOfText("pic"), hashOfText("notes")}, Stat: photos.StatIn(ctx, h.registry),
	})
	if err != nil || !slices.Equal(got.Known, []string{hashOfText("pic")}) {
		t.Errorf("photo check = %+v, %v; want the photo alone", got, err)
	}

	// A pre-edit hash names bytes that are no longer at the path.
	if err := h.database.Queries.SetPhotoEditHash(ctx, db.SetPhotoEditHashParams{
		RelPath: "users/bob/pic.jpg", ContentHash: sql.NullString{String: hashOfText("edited"), Valid: true},
		OriginalContentHash: sql.NullString{String: hashOfText("pic"), Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	h.expectUnknown(t, "pic")
}

func TestHashFiles_SkipsEmptyFilesAndBackups(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	h.write(t, "users/bob/empty.txt", "")
	h.write(t, "backups/data/pack", "pack")
	h.write(t, "backups/config", "config")
	h.write(t, "backups-of-mine/a.txt", "mine")
	if res := h.pass(t); res.Hashed != 1 {
		t.Errorf("pass = %+v, want only backups-of-mine/a.txt", res)
	}
	h.expectUnknown(t, "")
}

func TestHashFiles_StopsAndCarriesOn(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	for _, name := range []string{"a", "b", "c"} {
		h.write(t, "users/bob/"+name+".txt", name)
	}
	h.index.Build(context.Background(), h.registry)

	ctx, cancel := context.WithCancel(context.Background())
	params := h.params(ctx)
	asked := 0
	params.Now = func() time.Time {
		// Called once per file: stop as the second is reached.
		if asked++; asked == 2 {
			cancel()
		}
		return time.Now()
	}
	res, err := files.HashFiles(params)
	if !errors.Is(err, context.Canceled) || res.Hashed != 1 {
		t.Fatalf("stopped pass = %+v, %v; want 1 hashed and canceled", res, err)
	}
	h.expectKnown(t, "a", "users/bob/a.txt", true)
	h.expectUnknown(t, "c")
	if res, err := files.HashFiles(h.params(context.Background())); err != nil || res.Hashed != 2 {
		t.Errorf("next pass = %+v, %v; want the 2 left", res, err)
	}
	h.expectKnown(t, "c", "users/bob/c.txt", true)
}

func TestKnownFiles_RefusesBadRequests(t *testing.T) {
	t.Parallel()
	h := newKnownHarness(t)
	many := make([]string, files.MaxKnownFileHashes+1)
	for i := range many {
		many[i] = hashOfText("x")
	}
	for name, tc := range map[string]struct {
		body any
		want int
	}{
		"no hashes field": {map[string]any{}, http.StatusBadRequest},
		"not a hash":      {map[string]any{"hashes": []string{"abc"}}, http.StatusBadRequest},
		"uppercase":       {map[string]any{"hashes": []string{strings.ToUpper(hashOfText("x"))}}, http.StatusBadRequest},
		"too many":        {map[string]any{"hashes": many}, http.StatusBadRequest},
		"too large":       {map[string]any{"hashes": []string{strings.Repeat("a", 200<<10)}}, http.StatusRequestEntityTooLarge},
	} {
		if w := testkit.DoJSON(h.engine, http.MethodPost, "/api/v1/files/known-hashes", tc.body); w.Code != tc.want {
			t.Errorf("%s = %d, want %d: %s", name, w.Code, tc.want, w.Body.String())
		}
	}
	if got := h.known(t); len(got) != 0 {
		t.Errorf("known of nothing = %+v", got)
	}
}
