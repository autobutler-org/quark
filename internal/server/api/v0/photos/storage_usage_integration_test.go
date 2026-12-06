package v0_photos_test

import (
	"encoding/json"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// storageUsage is GET /photos/storage as the client reads it.
type storageUsage struct {
	Drives []struct {
		Serial     string `json:"serial"`
		PhotoBytes int64  `json:"photoBytes"`
		PhotoCount int    `json:"photoCount"`
	} `json:"drives"`
	Accounts []struct {
		Name string `json:"name"`
	} `json:"accounts"`
	Trash []struct {
		Bytes int64 `json:"bytes"`
	} `json:"trash"`
}

func (h photoHarness) storageUsage(t *testing.T) storageUsage {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v0/photos/storage", "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /photos/storage = %d: %s", w.Code, w.Body.String())
	}
	var got storageUsage
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	return got
}

// TestStorageUsage_AdminAndMember: an admin sees every photo and a split by
// account; a non-admin sees only the photos they can read and no split
// (#4189).
func TestStorageUsage_AdminAndMember(t *testing.T) {
	h := newPhotoHarness(t)
	h.grant(t, "shared", accessutil.Owner)

	admin := h.storageUsage(t)
	if len(admin.Drives) != 1 || admin.Drives[0].PhotoCount != 3 {
		t.Errorf("admin drives = %+v, want the three photos on the internal drive", admin.Drives)
	}
	if len(admin.Accounts) != 2 || admin.Accounts[0].Name != "bob" || admin.Accounts[1].Name != "" {
		t.Errorf("admin accounts = %+v, want bob's shared folder and the unowned one", admin.Accounts)
	}
	if admin.Trash == nil {
		t.Error("trash = null, want an empty list")
	}

	*h.principal = accessutil.Principal{UserID: h.userID}
	member := h.storageUsage(t)
	if len(member.Drives) != 1 || member.Drives[0].PhotoCount != 2 {
		t.Errorf("member drives = %+v, want the two shared photos", member.Drives)
	}
	if member.Accounts != nil {
		t.Errorf("member accounts = %+v, want none", member.Accounts)
	}
}
