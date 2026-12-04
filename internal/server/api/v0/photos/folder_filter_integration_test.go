package v0_photos_test

import (
	"context"
	"encoding/json"
	"net/http"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	v0_photos "github.com/autobutler-org/quark/internal/server/api/v0/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// TestListPhotos_FollowsTheCallersPhotoFolders: an account that excludes a
// folder no longer sees it in Photos and hears that a filter is on, while
// another admin with no rule still sees everything (#4172).
func TestListPhotos_FollowsTheCallersPhotoFolders(t *testing.T) {
	h := newPhotoHarness(t)
	ctx := context.Background()
	alice, err := h.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "alice", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := h.database.Queries.SetUserSettings(ctx, db.SetUserSettingsParams{
		UserID:   alice.ID,
		Settings: `{"themeColor":"","photoFolders":{"folders":[{"serial":"","path":"shared"}]}}`,
	}); err != nil {
		t.Fatal(err)
	}

	list := func() v0_photos.PaginatedPhotosResponse {
		t.Helper()
		w := h.do(http.MethodGet, "/api/v0/photos?sort=name&order=asc", "")
		var page v0_photos.PaginatedPhotosResponse
		if err := json.Unmarshal(w.Body.Bytes(), &page); err != nil {
			t.Fatalf("list = %d %s: %v", w.Code, w.Body.String(), err)
		}
		return page
	}
	paths := func(page v0_photos.PaginatedPhotosResponse) []string {
		var out []string
		for _, p := range page.Photos {
			out = append(out, p.RelPath)
		}
		slices.Sort(out)
		return out
	}

	*h.principal = accessutil.Principal{UserID: alice.ID, IsAdmin: true}
	page := list()
	if got := paths(page); !slices.Equal(got, []string{"private/c.jpg"}) || !page.FolderFilter {
		t.Errorf("alice listed %v (folderFilter %v), want only private/c.jpg with the filter on", got, page.FolderFilter)
	}

	*h.principal = accessutil.Principal{UserID: h.userID, IsAdmin: true}
	page = list()
	if got := paths(page); len(got) != 3 || page.FolderFilter {
		t.Errorf("bob listed %v (folderFilter %v), want all three with no filter", got, page.FolderFilter)
	}
}
