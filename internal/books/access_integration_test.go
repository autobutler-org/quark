package books_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// systemDevice is the internal drive at "/", whose files directory is the one
// the books walk reads under HOME.
type systemDevice struct{}

func (systemDevice) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "Internal", MountPoint: "/", IsInternal: true}}, nil
}

// TestListBooks_Access lists only the books a non-admin can read, against a
// real files directory and a migrated database, while an admin sees every book
// (#1904).
func TestListBooks_Access(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	filesDir, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"shared/a.pdf", "private/b.epub"} {
		full := filepath.Join(filesDir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("book"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	database := dbtest.NewDB(t)
	ctx := context.Background()
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	svc := storageutil.NewStorageService(systemDevice{})
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	principal := accessutil.System
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return principal }),
		testkit.WithRouter(books.NewRouter(books.Deps{
			Database:    database,
			Storage:     svc,
			VFSRegistry: registry,
		})),
	)

	list := func() []string {
		t.Helper()
		w := doGet(engine, "/api/v0/books")
		var books []books.BookJSON
		if err := json.Unmarshal(w.Body.Bytes(), &books); w.Code != http.StatusOK || err != nil {
			t.Fatalf("list = %d %s: %v", w.Code, w.Body.String(), err)
		}
		paths := make([]string, 0, len(books))
		for _, b := range books {
			paths = append(paths, filepath.ToSlash(b.RelPath))
		}
		slices.Sort(paths)
		return paths
	}

	if got := list(); len(got) != 2 {
		t.Errorf("admin books = %v, want both", got)
	}

	principal = accessutil.Principal{UserID: user.ID}
	if got := list(); len(got) != 0 {
		t.Errorf("books with no rows = %v, want none", got)
	}
	if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		RelPath: "shared",
		UserID:  sql.NullInt64{Int64: user.ID, Valid: true},
		Level:   accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	if got := list(); !slices.Equal(got, []string{"shared/a.pdf"}) {
		t.Errorf("books with a read share = %v, want [shared/a.pdf]", got)
	}
}

// A read grant on one drive does not reveal the same path on another. The
// book the grant names comes back with that drive's serial (#3712).
func TestListBooks_AccessOnSecondNamespace(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	internalFiles, err := storageutil.GetFilesDir()
	if err != nil {
		t.Fatal(err)
	}
	usbMount := t.TempDir()
	const serial = "STICK"
	svc := storageutil.NewStorageService(testkit.StaticDetector{Devices: []storageutil.Device{
		{Name: "Internal", MountPoint: "/", IsInternal: true},
		{Name: "USB", MountPoint: usbMount, UsbInfo: serialUsb{serial: serial}},
	}})
	usbFiles, err := storageutil.GetFilesDirForDevice(usbMount)
	if err != nil {
		t.Fatal(err)
	}
	writeBook := func(dir, rel string) {
		t.Helper()
		full := filepath.Join(dir, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte("book"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	writeBook(internalFiles, "shared/a.pdf")
	writeBook(usbFiles, "shared/a.pdf")
	writeBook(usbFiles, "library/novel.epub")

	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, vfs.NewStorageServiceVFS(svc, vfs.FilesNamespace(""))); err != nil {
		t.Fatal(err)
	}
	if _, err := vfs.SyncDeviceNamespaces(vfs.SyncDeviceNamespacesParams{Registry: registry, Storage: svc}); err != nil {
		t.Fatal(err)
	}

	database := dbtest.NewDB(t)
	ctx := context.Background()
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	grant := func(drive, rel string) {
		t.Helper()
		if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			DeviceSerial: drive,
			RelPath:      rel,
			UserID:       sql.NullInt64{Int64: user.ID, Valid: true},
			Level:        accessutil.Read.String(),
		}); err != nil {
			t.Fatal(err)
		}
	}
	grant("", "shared")
	grant(serial, "library")

	engine := testkit.NewTestEngine(
		testkit.WithPrincipal(accessutil.Principal{UserID: user.ID}),
		testkit.WithRouter(books.NewRouter(books.Deps{
			Database:    database,
			Storage:     svc,
			VFSRegistry: registry,
		})),
	)

	w := doGet(engine, "/api/v0/books")
	var books []books.BookJSON
	if err := json.Unmarshal(w.Body.Bytes(), &books); w.Code != http.StatusOK || err != nil {
		t.Fatalf("list = %d %s: %v", w.Code, w.Body.String(), err)
	}
	got := map[string]string{}
	for _, book := range books {
		got[book.DeviceSerial+"\t"+filepath.ToSlash(book.RelPath)] = book.DeviceSerial
	}
	want := map[string]string{
		"\tshared/a.pdf":                "",
		serial + "\tlibrary/novel.epub": serial,
	}
	if len(got) != len(want) {
		t.Fatalf("books = %v, want %v", got, want)
	}
	for key, drive := range want {
		if got[key] != drive {
			t.Errorf("%s deviceSerial = %q, want %q", key, got[key], drive)
		}
	}
}

// Once the library is built, a non-admin's listing and both aggregates count
// only the books the account can read. An author or series with none of
// them is not listed.
func TestListBooks_IndexedAccess(t *testing.T) {
	l := newLibrary(t)
	ctx := context.Background()
	rows := []db.UpsertBookParams{
		{RelPath: "shared/a.epub", Title: "A", Authors: `["Shared Author"]`, Series: "Shared Series", CoverKind: "package"},
		{RelPath: "shared/b.epub", Title: "B", Authors: `["Shared Author", "Private Author"]`},
		{RelPath: "private/c.epub", Title: "C", Authors: `["Private Author", "Hidden Author"]`, Series: "Hidden Series", CoverKind: "package"},
	}
	upsert := func() {
		t.Helper()
		for _, row := range rows {
			row.Format, row.SortTitle, row.Identifiers = "epub", row.Title, "[]"
			if err := l.database.Queries.UpsertBook(ctx, row); err != nil {
				t.Fatal(err)
			}
		}
	}
	// The rows go in first, so the ids follow this order rather than the
	// order the backfill's parallel readers happen to finish in.
	upsert()
	for _, row := range rows {
		l.write(row.RelPath)
	}
	l.backfill()
	upsert()
	user, err := l.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := l.database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		RelPath: "shared", UserID: sql.NullInt64{Int64: user.ID, Valid: true}, Level: accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}

	groups := func(path string) string {
		t.Helper()
		var out []books.GroupJSON
		l.get(path, &out)
		return groupsString(out)
	}
	if got := l.titles("/api/v0/books"); !slices.Equal(got, []string{"A", "B", "C"}) {
		t.Errorf("admin books = %v", got)
	}
	if got := groups("/api/v0/books/authors"); got != `[{"name":"Hidden Author","bookCount":1,"cover":{"relPath":"private/c.epub","deviceSerial":""}},`+
		`{"name":"Private Author","bookCount":2,"cover":{"relPath":"private/c.epub","deviceSerial":""}},`+
		`{"name":"Shared Author","bookCount":2,"cover":{"relPath":"shared/a.epub","deviceSerial":""}}]` {
		t.Errorf("admin authors = %s", got)
	}

	l.principal = accessutil.Principal{UserID: user.ID}
	if got := l.titles("/api/v0/books"); !slices.Equal(got, []string{"A", "B"}) {
		t.Errorf("member books = %v", got)
	}
	var page []books.BookJSON
	cursor := l.get("/api/v0/books?limit=1&sort=added", &page)
	if len(page) != 1 || page[0].Title != "B" || cursor == "" {
		t.Fatalf("member page 1 = %+v %q", page, cursor)
	}
	if next := l.get("/api/v0/books?limit=1&sort=added&cursor="+cursor, &page); len(page) != 1 || page[0].Title != "A" || next != "" {
		t.Errorf("member page 2 = %+v %q", page, next)
	}
	if got := groups("/api/v0/books/authors"); got != `[{"name":"Private Author","bookCount":1},`+
		`{"name":"Shared Author","bookCount":2,"cover":{"relPath":"shared/a.epub","deviceSerial":""}}]` {
		t.Errorf("member authors = %s", got)
	}
	if got := groups("/api/v0/books/series"); got != `[{"name":"Shared Series","bookCount":1,"cover":{"relPath":"shared/a.epub","deviceSerial":""}}]` {
		t.Errorf("member series = %s", got)
	}

	// No grant at all: nothing listed, nothing counted.
	other, err := l.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "eve", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	l.principal = accessutil.Principal{UserID: other.ID}
	if got := l.titles("/api/v0/books"); len(got) != 0 {
		t.Errorf("no grant books = %v", got)
	}
	for _, path := range []string{"/api/v0/books/authors", "/api/v0/books/series"} {
		if got := groups(path); got != "[]" {
			t.Errorf("no grant %s = %s", path, got)
		}
	}
}
