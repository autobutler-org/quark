package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// metadataOf answers GET /photos/metadata for rel.
func (h photoHarness) metadataOf(t *testing.T, rel string) photos.PhotoMetadataJSON {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/metadata?relPath="+rel, "")
	if w.Code != http.StatusOK {
		t.Fatalf("metadata %s = %d %s", rel, w.Code, w.Body.String())
	}
	var meta photos.PhotoMetadataJSON
	if err := json.Unmarshal(w.Body.Bytes(), &meta); err != nil {
		t.Fatal(err)
	}
	return meta
}

// searchNames answers GET /photos?q=query plus extra, as file names, sorted.
func (h photoHarness) searchNames(t *testing.T, query, extra string) []string {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos?limit=50&q="+query+extra, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos?q=%s%s = %d %s", query, extra, w.Code, w.Body.String())
	}
	var page photos.PaginatedPhotosResponse
	if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
		t.Fatal(err)
	}
	names := []string{}
	for _, p := range page.Photos {
		names = append(names, p.RelPath)
	}
	slices.Sort(names)
	if page.Total != len(names) {
		t.Errorf("total = %d for %d photos listed", page.Total, len(names))
	}
	return names
}

// A caption belongs to the photo (#4176): the account that can write to it
// saves one, an account that can only read sees it and is refused, and
// search finds the photo by a word of it.
func TestPhotoCaption_SaveShowAndSearch(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	h.grant(t, "shared", accessutil.Read)
	h.grant(t, "shared/sub", accessutil.Write)
	*h.principal = accessutil.Principal{UserID: h.userID}

	// Read access: the caption cannot be changed.
	if w := h.do(http.MethodPut, "/api/v0/photos/caption", `{"relPath":"shared/a.jpg","caption":"Mine now"}`); w.Code != http.StatusForbidden {
		t.Errorf("PUT caption with read access = %d, want 403: %s", w.Code, w.Body.String())
	}
	if w := h.do(http.MethodPut, "/api/v0/photos/caption", `{"relPath":"private/c.jpg","caption":"Hidden"}`); w.Code != http.StatusNotFound {
		t.Errorf("PUT caption on an unreadable photo = %d, want 404: %s", w.Code, w.Body.String())
	}
	if meta := h.metadataOf(t, "shared/a.jpg"); meta.CanEditCaption || meta.Caption != "" {
		t.Errorf("read-only metadata = caption %q, canEdit %v; want none and false", meta.Caption, meta.CanEditCaption)
	}

	// Write access: saved, trimmed, shown.
	w := h.do(http.MethodPut, "/api/v0/photos/caption", `{"relPath":"shared/sub/b.jpg","caption":"  Grandma's 90th, back garden  "}`)
	if w.Code != http.StatusOK || !strings.Contains(w.Body.String(), `"caption":"Grandma's 90th, back garden"`) {
		t.Fatalf("PUT caption = %d %s", w.Code, w.Body.String())
	}
	if meta := h.metadataOf(t, "shared/sub/b.jpg"); !meta.CanEditCaption || meta.Caption != "Grandma's 90th, back garden" {
		t.Errorf("metadata = caption %q, canEdit %v", meta.Caption, meta.CanEditCaption)
	}
	long := strings.Repeat("a", photos.MaxCaptionRunes+1)
	if w := h.do(http.MethodPut, "/api/v0/photos/caption", `{"relPath":"shared/sub/b.jpg","caption":"`+long+`"}`); w.Code != http.StatusBadRequest {
		t.Errorf("an overlong caption = %d, want 400", w.Code)
	}

	// Another account with read access sees the same caption.
	alice, err := h.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "alice", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{RelPath: "shared", UserID: sql.NullInt64{Int64: alice.ID, Valid: true}, Level: accessutil.Read.String()}); err != nil {
		t.Fatal(err)
	}
	*h.principal = accessutil.Principal{UserID: alice.ID}
	if meta := h.metadataOf(t, "shared/sub/b.jpg"); meta.CanEditCaption || meta.Caption != "Grandma's 90th, back garden" {
		t.Errorf("alice's metadata = caption %q, canEdit %v; want bob's caption and false", meta.Caption, meta.CanEditCaption)
	}

	// Search: a word of the caption, ignoring case, in All photos and in the
	// Favorites view; a photo the caller cannot read is never found.
	if got := h.searchNames(t, "GARDEN", ""); !slices.Equal(got, []string{"shared/sub/b.jpg"}) {
		t.Errorf("search garden = %v", got)
	}
	if err := h.database.Queries.UpsertPhotoCaption(ctx, db.UpsertPhotoCaptionParams{RelPath: "private/c.jpg", Caption: "Garden party"}); err != nil {
		t.Fatal(err)
	}
	if got := h.searchNames(t, "garden", ""); !slices.Equal(got, []string{"shared/sub/b.jpg"}) {
		t.Errorf("search garden with an unreadable match = %v", got)
	}
	if err := h.database.Queries.AddFavorite(ctx, db.AddFavoriteParams{UserID: alice.ID, RelPath: "shared/sub/b.jpg"}); err != nil {
		t.Fatal(err)
	}
	if got := h.searchNames(t, "garden", "&favorite=true"); !slices.Equal(got, []string{"shared/sub/b.jpg"}) {
		t.Errorf("search garden among favorites = %v", got)
	}
	if got := h.searchNames(t, "b.jpg", ""); !slices.Equal(got, []string{"shared/sub/b.jpg"}) {
		t.Errorf("search by file name = %v", got)
	}

	// Clearing it removes the typed caption.
	*h.principal = accessutil.Principal{UserID: h.userID}
	if w := h.do(http.MethodPut, "/api/v0/photos/caption", `{"relPath":"shared/sub/b.jpg","caption":""}`); w.Code != http.StatusOK {
		t.Fatalf("clear caption = %d %s", w.Code, w.Body.String())
	}
	if meta := h.metadataOf(t, "shared/sub/b.jpg"); meta.Caption != "" {
		t.Errorf("after clearing caption = %q", meta.Caption)
	}
	if got := h.searchNames(t, "garden", ""); len(got) != 0 {
		t.Errorf("search garden after clearing = %v", got)
	}
}
