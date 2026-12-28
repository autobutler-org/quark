package files_test

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

type fileTagHarness struct {
	srv      *httptest.Server
	database *db.DatabaseSqlc
	storage  *storageutil.StorageService
	registry vfs.Registry
	fsys     *vfstest.MemVFS
	bus      *eventbus.Bus
	events   <-chan eventbus.Event
	users    map[string]int64
}

type fileTagCountResp struct {
	ID    int64  `json:"id"`
	Name  string `json:"name"`
	Count int64  `json:"count"`
}

type fileTagResp struct {
	ID   int64  `json:"id"`
	Name string `json:"name"`
}

type applyFileTagsResp struct {
	Tagged  int           `json:"tagged"`
	Skipped int           `json:"skipped"`
	Tags    []fileTagResp `json:"tags"`
}

// newFileTagHarness serves /files and /files/tags to three accounts: admin,
// ann (reads shared/ and ann/), and ben (reads shared/ and ben/). ?as= picks
// the caller.
func newFileTagHarness(t *testing.T) fileTagHarness {
	t.Helper()
	store := testkit.NewTempStorage(t)
	database := dbtest.NewDB(t)
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	registry := vfs.NewRegistry()
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	users := map[string]int64{}
	for _, name := range []string{"admin", "ann", "ben"} {
		users[name] = testkit.CreateUser(t, database, name).ID
	}
	for _, grant := range []struct{ user, path string }{
		{"ann", "shared"}, {"ann", "ann"}, {"ben", "shared"}, {"ben", "ben"},
	} {
		testkit.GrantPathAccess(t, database, users[grant.user], grant.path, accessutil.Read)
	}
	bus, events := testkit.NewEventBus(t)
	engine := testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
			as := c.Query("as")
			return accessutil.Principal{UserID: users[as], IsAdmin: as == "admin"}
		}),
		testkit.WithRouter(files.NewRouter(files.Deps{
			Database:    database,
			EventBus:    bus,
			Storage:     store.Service,
			VFSRegistry: registry,
		})),
		testkit.WithRouter(files.NewTagsRouter(files.TagsDeps{
			Database: database,
			EventBus: bus,
			Storage:  store.Service,
		})),
	)
	return fileTagHarness{
		srv:      testkit.NewServer(t, engine),
		database: database,
		storage:  store.Service,
		registry: registry,
		fsys:     fsys,
		bus:      bus,
		events:   events,
		users:    users,
	}
}

func (h fileTagHarness) writeFile(t *testing.T, relPath string) {
	t.Helper()
	if err := h.fsys.Write(context.Background(), relPath, strings.NewReader("content"), vfs.WriteOptions{}); err != nil {
		t.Fatalf("write %q: %v", relPath, err)
	}
}

func (h fileTagHarness) expect(t *testing.T, want int, method, path, as, body string, out any) {
	t.Helper()
	sep := "?"
	if strings.Contains(path, "?") {
		sep = "&"
	}
	req, err := http.NewRequest(method, h.srv.URL+"/api/v1"+path+sep+"as="+as, strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = res.Body.Close() }()
	raw, _ := io.ReadAll(res.Body)
	if res.StatusCode != want {
		t.Fatalf("%s %s as %s = %d %s, want %d", method, path, as, res.StatusCode, raw, want)
	}
	if out != nil {
		if err := json.Unmarshal(raw, out); err != nil {
			t.Fatalf("%s %s: %v in %s", method, path, err, raw)
		}
	}
}

func (h fileTagHarness) listTags(t *testing.T, as string) []fileTagCountResp {
	t.Helper()
	var tags []fileTagCountResp
	h.expect(t, http.StatusOK, http.MethodGet, "/files/tags", as, "", &tags)
	return tags
}

func (h fileTagHarness) createTag(t *testing.T, as, name string) int64 {
	t.Helper()
	var tag fileTagResp
	h.expect(t, http.StatusCreated, http.MethodPost, "/files/tags", as, fmt.Sprintf(`{"name":%q}`, name), &tag)
	return tag.ID
}

func (h fileTagHarness) itemTags(t *testing.T, as, relPath string) []fileTagResp {
	t.Helper()
	var tags []fileTagResp
	h.expect(t, http.StatusOK, http.MethodGet, "/files/tags/item?relPath="+relPath, as, "", &tags)
	return tags
}

func (h fileTagHarness) byTag(t *testing.T, as string, tagIDs ...int64) []files.FileNode {
	t.Helper()
	parts := make([]string, 0, len(tagIDs))
	for _, id := range tagIDs {
		parts = append(parts, fmt.Sprintf("tag=%d", id))
	}
	var nodes []files.FileNode
	h.expect(t, http.StatusOK, http.MethodGet, "/files/by-tag?"+strings.Join(parts, "&"), as, "", &nodes)
	return nodes
}

func (h fileTagHarness) heardTagEvents() []int64 {
	var out []int64
	for {
		select {
		case evt := <-h.events:
			if data, ok := evt.Data.(eventbus.PhotoTagsChanged); ok && evt.Kind == eventbus.EventPhotoTagsChanged {
				out = append(out, data.UserID)
			}
		default:
			return out
		}
	}
}

func nodePaths(nodes []files.FileNode) []string {
	paths := make([]string, 0, len(nodes))
	for _, n := range nodes {
		paths = append(paths, n.DirPath)
	}
	return paths
}

// TestFileTags_Lifecycle creates, applies to files and folders, lists with
// counts, filters by tag (AND), renames, removes, and deletes, publishing an
// event to the owner on every mutation.
func TestFileTags_Lifecycle(t *testing.T) {
	t.Parallel()
	h := newFileTagHarness(t)
	ann := h.users["ann"]
	h.writeFile(t, "shared/tax.pdf")
	h.writeFile(t, "ann/notes.txt")
	h.writeFile(t, "ann/projects/plan.md")
	h.writeFile(t, "ben/secret.pdf")

	taxes := h.createTag(t, "ann", "Taxes")
	h.expect(t, http.StatusConflict, http.MethodPost, "/files/tags", "ann", `{"name":"  taxes "}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/files/tags", "ann", `{"name":"   "}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPost, "/files/tags", "ann", `{"name":`, nil)

	var applied applyFileTagsResp
	h.expect(t, http.StatusOK, http.MethodPost, "/files/tags/apply", "ann",
		`{"files":[{"relPath":"shared/tax.pdf"},{"relPath":"ann/notes.txt"},{"relPath":"ann/projects"},{"relPath":"ben/secret.pdf"}],"add":["taxes","Urgent"]}`,
		&applied)
	if applied.Tagged != 3 || applied.Skipped != 1 || len(applied.Tags) != 2 ||
		applied.Tags[0].ID != taxes || applied.Tags[0].Name != "Taxes" || applied.Tags[1].Name != "Urgent" {
		t.Fatalf("apply = %+v, want 3 tagged, 1 skipped, [Taxes Urgent]", applied)
	}
	urgent := applied.Tags[1].ID

	if got := h.listTags(t, "ann"); len(got) != 2 ||
		got[0] != (fileTagCountResp{taxes, "Taxes", 3}) ||
		got[1] != (fileTagCountResp{urgent, "Urgent", 3}) {
		t.Fatalf("list = %+v, want Taxes=3 and Urgent=3", got)
	}

	// Filter by both tags returns the folder first, then files alphabetically.
	if got := nodePaths(h.byTag(t, "ann", taxes, urgent)); !slices.Equal(got, []string{"ann/projects", "ann/notes.txt", "shared/tax.pdf"}) {
		t.Fatalf("by-tag(Taxes, Urgent) = %v", got)
	}

	// Remove Urgent from ann/notes.txt: AND filter drops it, Taxes filter keeps it.
	h.expect(t, http.StatusOK, http.MethodPost, "/files/tags/apply", "ann",
		fmt.Sprintf(`{"files":[{"relPath":"ann/notes.txt"}],"remove":[%d]}`, urgent), &applied)
	if got := nodePaths(h.byTag(t, "ann", taxes, urgent)); !slices.Equal(got, []string{"ann/projects", "shared/tax.pdf"}) {
		t.Fatalf("by-tag after remove = %v", got)
	}
	if got := h.itemTags(t, "ann", "ann/notes.txt"); !slices.Equal(got, []fileTagResp{{ID: taxes, Name: "Taxes"}}) {
		t.Fatalf("itemTags(ann/notes.txt) = %+v, want [Taxes]", got)
	}

	// Rename Taxes -> Tax Returns; collision with Urgent is 409.
	var renamed fileTagResp
	h.expect(t, http.StatusOK, http.MethodPatch, fmt.Sprintf("/files/tags/%d", taxes), "ann", `{"name":"Tax Returns"}`, &renamed)
	if renamed.ID != taxes || renamed.Name != "Tax Returns" {
		t.Fatalf("rename = %+v, want Tax Returns", renamed)
	}
	h.expect(t, http.StatusConflict, http.MethodPatch, fmt.Sprintf("/files/tags/%d", urgent), "ann", `{"name":"tax returns"}`, nil)
	h.expect(t, http.StatusBadRequest, http.MethodPatch, fmt.Sprintf("/files/tags/%d", urgent), "ann", `{"name":""}`, nil)
	h.expect(t, http.StatusNotFound, http.MethodPatch, "/files/tags/nope", "ann", `{"name":"x"}`, nil)

	// Delete Urgent; Tax Returns remains on its 3 items.
	h.expect(t, http.StatusNoContent, http.MethodDelete, fmt.Sprintf("/files/tags/%d", urgent), "ann", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodDelete, fmt.Sprintf("/files/tags/%d", urgent), "ann", "", nil)
	if got := h.listTags(t, "ann"); !slices.Equal(got, []fileTagCountResp{{taxes, "Tax Returns", 3}}) {
		t.Fatalf("list after delete = %+v, want [Tax Returns=3]", got)
	}

	// Bad/missing query params on by-tag and item.
	h.expect(t, http.StatusBadRequest, http.MethodGet, "/files/by-tag", "ann", "", nil)
	h.expect(t, http.StatusNotFound, http.MethodGet, "/files/by-tag?tag=bad", "ann", "", nil)
	h.expect(t, http.StatusBadRequest, http.MethodGet, "/files/tags/item", "ann", "", nil)

	// create, apply, remove, rename, delete: 5 events, all for ann.
	heard := h.heardTagEvents()
	if len(heard) != 5 {
		t.Fatalf("heard %v, want 5 tag events", heard)
	}
	for _, userID := range heard {
		if userID != ann {
			t.Errorf("event userID = %d, want ann (%d)", userID, ann)
		}
	}
}

// TestFileTags_PerAccountIsolation verifies that one account's tags are never
// visible to or mutable by another account — including an admin — even on a
// shared file both accounts can read.
func TestFileTags_PerAccountIsolation(t *testing.T) {
	t.Parallel()
	h := newFileTagHarness(t)
	h.writeFile(t, "shared/budget.pdf")
	h.writeFile(t, "ann/private.txt")

	annTag := h.createTag(t, "ann", "Taxes")
	h.expect(t, http.StatusOK, http.MethodPost, "/files/tags/apply", "ann",
		`{"files":[{"relPath":"shared/budget.pdf"},{"relPath":"ann/private.txt"}],"add":["Taxes"]}`, nil)

	for _, as := range []string{"ben", "admin"} {
		if got := h.listTags(t, as); len(got) != 0 {
			t.Errorf("%s listTags = %+v, want empty", as, got)
		}
		if got := h.itemTags(t, as, "shared/budget.pdf"); len(got) != 0 {
			t.Errorf("%s itemTags(shared/budget.pdf) = %+v, want empty", as, got)
		}
		h.expect(t, http.StatusNotFound, http.MethodPatch, fmt.Sprintf("/files/tags/%d", annTag), as, `{"name":"Stolen"}`, nil)
		h.expect(t, http.StatusNotFound, http.MethodDelete, fmt.Sprintf("/files/tags/%d", annTag), as, "", nil)
		h.expect(t, http.StatusNotFound, http.MethodPost, "/files/tags/apply", as,
			fmt.Sprintf(`{"files":[{"relPath":"shared/budget.pdf"}],"remove":[%d]}`, annTag), nil)
		h.expect(t, http.StatusNotFound, http.MethodGet, fmt.Sprintf("/files/by-tag?tag=%d", annTag), as, "", nil)
	}

	// Ben can create his own "Taxes" tag on the same shared file; each account
	// sees only its own tag on shared/budget.pdf.
	benTag := h.createTag(t, "ben", "Taxes")
	h.expect(t, http.StatusOK, http.MethodPost, "/files/tags/apply", "ben",
		`{"files":[{"relPath":"shared/budget.pdf"}],"add":["Taxes"]}`, nil)

	if got := h.itemTags(t, "ann", "shared/budget.pdf"); !slices.Equal(got, []fileTagResp{{ID: annTag, Name: "Taxes"}}) {
		t.Errorf("ann itemTags = %+v, want only ann's tag (%d)", got, annTag)
	}
	if got := h.itemTags(t, "ben", "shared/budget.pdf"); !slices.Equal(got, []fileTagResp{{ID: benTag, Name: "Taxes"}}) {
		t.Errorf("ben itemTags = %+v, want only ben's tag (%d)", got, benTag)
	}
	if got := h.itemTags(t, "admin", "shared/budget.pdf"); len(got) != 0 {
		t.Errorf("admin itemTags = %+v, want empty", got)
	}

	// Ben cannot query tags on a file he cannot read.
	h.expect(t, http.StatusNotFound, http.MethodGet, "/files/tags/item?relPath=ann/private.txt", "ben", "", nil)
}

// TestFileTags_FollowsRenameAndMove verifies that tags follow non-photo files
// and folders through file rename, file move, and folder rename.
func TestFileTags_FollowsRenameAndMove(t *testing.T) {
	t.Parallel()
	h := newFileTagHarness(t)
	ctx := context.Background()
	h.writeFile(t, "ann/tax.pdf")
	h.writeFile(t, "ann/projects/2026/budget.qsheet")

	var applied applyFileTagsResp
	h.expect(t, http.StatusOK, http.MethodPost, "/files/tags/apply", "ann",
		`{"files":[{"relPath":"ann/tax.pdf"},{"relPath":"ann/projects"},{"relPath":"ann/projects/2026/budget.qsheet"}],"add":["Finance"]}`,
		&applied)
	finance := applied.Tags[0].ID

	for _, move := range [][2]string{
		{"ann/tax.pdf", "ann/2025-tax.pdf"},
		{"ann/projects", "ann/archive/projects"},
	} {
		if err := files.MoveFile(files.MoveFileParams{
			Ctx: ctx, Registry: h.registry, EventBus: h.bus, Database: h.database,
			OldFilePath: move[0], NewFilePath: move[1],
		}); err != nil {
			t.Fatalf("MoveFile(%q -> %q): %v", move[0], move[1], err)
		}
	}

	if got := h.itemTags(t, "ann", "ann/tax.pdf"); len(got) != 0 {
		t.Errorf("old file path still has tags: %+v", got)
	}
	if got := h.itemTags(t, "ann", "ann/2025-tax.pdf"); !slices.Equal(got, []fileTagResp{{ID: finance, Name: "Finance"}}) {
		t.Errorf("renamed file tags = %+v, want [Finance]", got)
	}
	if got := h.itemTags(t, "ann", "ann/archive/projects/2026/budget.qsheet"); !slices.Equal(got, []fileTagResp{{ID: finance, Name: "Finance"}}) {
		t.Errorf("moved nested file tags = %+v, want [Finance]", got)
	}
	want := []string{"ann/archive/projects", "ann/2025-tax.pdf", "ann/archive/projects/2026/budget.qsheet"}
	if got := nodePaths(h.byTag(t, "ann", finance)); !slices.Equal(got, want) {
		t.Errorf("by-tag after moves = %v, want %v", got, want)
	}
}

// TestFileTags_SharedWithPhotosWithoutInflatingPhotoCounts verifies that Files
// and Photos share one tagging system while Photos tag counts leave out
// non-photo files.
func TestFileTags_SharedWithPhotosWithoutInflatingPhotoCounts(t *testing.T) {
	t.Parallel()
	h := newFileTagHarness(t)
	h.writeFile(t, "shared/beach.jpg")
	h.writeFile(t, "shared/tax.pdf")

	var applied applyFileTagsResp
	h.expect(t, http.StatusOK, http.MethodPost, "/files/tags/apply", "ann",
		`{"files":[{"relPath":"shared/beach.jpg"},{"relPath":"shared/tax.pdf"}],"add":["Summer"]}`,
		&applied)
	summer := applied.Tags[0].ID

	if got := h.listTags(t, "ann"); !slices.Equal(got, []fileTagCountResp{{ID: summer, Name: "Summer", Count: 2}}) {
		t.Fatalf("files listTags = %+v, want Summer count 2", got)
	}

	accessLoaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       context.Background(),
		Database:  h.database,
		Storage:   h.storage,
		Principal: accessutil.Principal{UserID: h.users["ann"]},
	})
	if err != nil {
		t.Fatal(err)
	}
	photoTags, err := photos.ListTags(photos.ListTagsParams{
		Ctx:      context.Background(),
		Database: h.database,
		UserID:   h.users["ann"],
		Access:   accessLoaded.Access,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(photoTags.Tags) != 1 || photoTags.Tags[0].Tag.ID != summer || photoTags.Tags[0].Count != 1 {
		t.Fatalf("photos.ListTags = %+v, want Summer counting only beach.jpg (1)", photoTags.Tags)
	}
}

// TestFileTags_ByTagSkipsMissingAndFiltersSerial verifies that GET /files/by-tag
// skips files removed from disk and respects the serial filter.
func TestFileTags_ByTagSkipsMissingAndFiltersSerial(t *testing.T) {
	t.Parallel()
	h := newFileTagHarness(t)
	h.writeFile(t, "ann/kept.pdf")
	tagID := h.createTag(t, "ann", "Work")

	// Tag a real file and a stale path that does not exist on disk.
	for _, p := range []string{"ann/kept.pdf", "ann/gone.pdf"} {
		if err := h.database.Queries.AddPhotoTagItem(context.Background(), db.AddPhotoTagItemParams{
			TagID: tagID, DeviceSerial: "", RelPath: p,
		}); err != nil {
			t.Fatal(err)
		}
	}

	if got := nodePaths(h.byTag(t, "ann", tagID)); !slices.Equal(got, []string{"ann/kept.pdf"}) {
		t.Fatalf("by-tag = %v, want only ann/kept.pdf", got)
	}

	var filtered []files.FileNode
	h.expect(t, http.StatusOK, http.MethodGet, fmt.Sprintf("/files/by-tag?tag=%d&serial=USB-OTHER", tagID), "ann", "", &filtered)
	if len(filtered) != 0 {
		t.Fatalf("by-tag with other serial = %+v, want empty", filtered)
	}
}
