package photos_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/trash"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// sized is content of n bytes, so a test reads a total straight off its
// fixture.
func sized(n int) string { return strings.Repeat("x", n) }

// TestStorageUsage_TotalsPhotosAndVideosPerDrive: the storage view shows,
// for each drive, how much space photos take and how much videos take
// (#4189). A Live Photo's companion video is not listed, but it takes space,
// so it counts as a video. Files Photos does not show count for nothing.
func TestStorageUsage_TotalsPhotosAndVideosPerDrive(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t,
		map[string]string{
			"beach.jpg":  sized(10),
			"IMG_1.HEIC": sized(20),
			"IMG_1.MOV":  sized(300),
			"party.mp4":  sized(400),
			"notes.txt":  sized(5000),
		},
		map[string]string{"trip/a.png": sized(7), "trip/b.mkv": sized(90)},
	)
	result, err := photos.StorageUsage(photos.StorageUsageParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
	})
	if err != nil {
		t.Fatal(err)
	}
	want := []photos.MediaUsage{
		{Serial: "", PhotoBytes: 30, PhotoCount: 2, VideoBytes: 700, VideoCount: 2},
		{Serial: usbSerial, PhotoBytes: 7, PhotoCount: 1, VideoBytes: 90, VideoCount: 1},
	}
	if !slices.Equal(result.Drives, want) {
		t.Errorf("drives = %+v, want %+v", result.Drives, want)
	}
	if result.Trash == nil || len(result.Trash) != 0 {
		t.Errorf("trash = %+v, want none from namespaces without a trash", result.Trash)
	}
}

// TestStorageUsage_MemberCountsOnlyWhatTheyCanRead: a non-admin sees their
// own numbers, never a household's, and no per-account split.
func TestStorageUsage_MemberCountsOnlyWhatTheyCanRead(t *testing.T) {
	registry := newPhotoRegistry(t, "shared/a.jpg", "shared/b.jpg", "private/c.jpg")
	database := dbtest.NewDB(t)
	access := userAccess(t, database, "shared")

	result, err := photos.StorageUsage(photos.StorageUsageParams{
		Ctx: context.Background(), Registry: registry, Access: access, Queries: database.Queries,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Drives) != 1 || result.Drives[0].PhotoCount != 2 {
		t.Errorf("drives = %+v, want the two shared photos", result.Drives)
	}
	if result.Accounts != nil {
		t.Errorf("accounts = %+v, want none for a non-admin", result.Accounts)
	}
}

// TestStorageUsage_AdminSplitsByFolderOwner: an admin sees each account's
// share, counted by who owns the folder a file sits in rather than by who can
// read it. A folder nobody owns counts under the empty name, last.
func TestStorageUsage_AdminSplitsByFolderOwner(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	registry := twoDevices(t,
		map[string]string{
			"users/alice/a.jpg":         sized(10),
			"users/alice/trip/b.mp4":    sized(200),
			"users/bob/c.jpg":           sized(30),
			"users/bob/for-alice/d.jpg": sized(4),
			"loose.jpg":                 sized(5),
		},
		map[string]string{"bob-usb/e.png": sized(6)},
	)
	database := dbtest.NewDB(t)
	grant := func(username, serial, relPath string, level accessutil.Level) {
		t.Helper()
		user, err := database.Queries.GetUserByUsername(ctx, username)
		if err != nil {
			user, err = database.Queries.CreateUser(ctx, db.CreateUserParams{Username: username, PasswordHash: "h", RecoveryPhraseHash: "r"})
			if err != nil {
				t.Fatal(err)
			}
		}
		if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
			DeviceSerial: serial, RelPath: relPath,
			UserID: sql.NullInt64{Int64: user.ID, Valid: true}, Level: level.String(),
		}); err != nil {
			t.Fatal(err)
		}
	}
	grant("alice", "", "users/alice", accessutil.Owner)
	grant("bob", "", "users/bob", accessutil.Owner)
	grant("bob", usbSerial, "bob-usb", accessutil.Owner)
	// Alice can read Bob's folder, but it is still Bob's.
	grant("alice", "", "users/bob/for-alice", accessutil.Read)

	result, err := photos.StorageUsage(photos.StorageUsageParams{
		Ctx: ctx, Registry: registry, Access: systemAccess(t), Queries: database.Queries,
	})
	if err != nil {
		t.Fatal(err)
	}
	want := []photos.AccountMediaUsage{
		{Name: "alice", Drives: []photos.MediaUsage{{PhotoBytes: 10, PhotoCount: 1, VideoBytes: 200, VideoCount: 1}}},
		{Name: "bob", Drives: []photos.MediaUsage{
			{PhotoBytes: 34, PhotoCount: 2},
			{Serial: usbSerial, PhotoBytes: 6, PhotoCount: 1},
		}},
		{Name: "", Drives: []photos.MediaUsage{{PhotoBytes: 5, PhotoCount: 1}}},
	}
	if len(result.Accounts) != len(want) {
		t.Fatalf("accounts = %+v, want %+v", result.Accounts, want)
	}
	for i, account := range result.Accounts {
		if account.Name != want[i].Name || !slices.Equal(account.Drives, want[i].Drives) {
			t.Errorf("account %d = %+v, want %+v", i, account, want[i])
		}
	}
}

// TestStorageUsage_CountsTheTrashApart: what sits in the trash is reported
// on its own, never in the photo and video totals.
func TestStorageUsage_CountsTheTrashApart(t *testing.T) {
	t.Parallel()
	mount := t.TempDir()
	svc := storageutil.NewStorageService(detector{devices: []storageutil.Device{
		{Name: "Internal", MountPoint: mount, IsInternal: true},
	}})
	registry := deviceRegistry(t, svc)
	filesDir := filepath.Join(mount, "quark", "data", "files")
	if err := os.MkdirAll(filesDir, 0o755); err != nil {
		t.Fatal(err)
	}
	for name, n := range map[string]int{"keep.jpg": 10, "gone.mp4": 250} {
		if err := os.WriteFile(filepath.Join(filesDir, name), []byte(sized(n)), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := trash.Trash(trash.TrashParams{
		Device: trash.Device{Registry: registry}, Paths: []string{"gone.mp4"},
	}); err != nil {
		t.Fatal(err)
	}

	result, err := photos.StorageUsage(photos.StorageUsageParams{
		Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []photos.MediaUsage{{PhotoBytes: 10, PhotoCount: 1}}; !slices.Equal(result.Drives, want) {
		t.Errorf("drives = %+v, want %+v", result.Drives, want)
	}
	if want := []photos.TrashUsage{{Bytes: 250, Count: 1}}; !slices.Equal(result.Trash, want) {
		t.Errorf("trash = %+v, want %+v", result.Trash, want)
	}
}

// TestListPhotos_SortSizeLargestFirstAndPaged: the storage view's biggest
// items are the library sorted by size, largest first, a page at a time.
func TestListPhotos_SortSizeLargestFirstAndPaged(t *testing.T) {
	t.Parallel()
	registry := twoDevices(t,
		map[string]string{"a.jpg": sized(3), "b.mp4": sized(50), "c.png": sized(20)},
		map[string]string{"d.jpg": sized(40)},
	)
	var got []string
	for offset := 0; ; offset += 2 {
		page, err := photos.ListPhotos(photos.ListPhotosParams{
			Ctx: context.Background(), Registry: registry, Access: systemAccess(t),
			Sort: photos.ParseSort("size"), Order: photos.OrderDesc,
			IncludeVideos: true, Offset: offset, Limit: 2,
		})
		if err != nil {
			t.Fatal(err)
		}
		if page.Total != 4 {
			t.Fatalf("total = %d, want 4", page.Total)
		}
		if len(page.Photos) == 0 {
			break
		}
		for _, p := range page.Photos {
			got = append(got, p.FileName)
		}
	}
	if want := []string{"b.mp4", "d.jpg", "c.png", "a.jpg"}; !slices.Equal(got, want) {
		t.Errorf("order = %v, want %v", got, want)
	}
}

type detector struct{ devices []storageutil.Device }

func (d detector) DetectDevices() ([]storageutil.Device, error) { return d.devices, nil }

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
	w := h.do(http.MethodGet, "/api/v1/photos/storage", "")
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
