// cspell:ignore phototagutil

package photos

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/visibilityutil"
)

const serial = "USB-3567"

// tagFixture is two accounts on one database: alice, an admin who reads every
// photo, and bob, who reads only the shared folder of a USB drive.
type tagFixture struct {
	ctx      context.Context
	database *db.DatabaseSqlc
	alice    int64
	bob      int64
	// aliceAccess reads everything; bobAccess reads shared/ only.
	aliceAccess accessutil.Access
	bobAccess   accessutil.Access
}

var (
	shared  = TaggedPhoto{DeviceSerial: serial, RelPath: "shared/a.jpg"}
	shared2 = TaggedPhoto{DeviceSerial: serial, RelPath: "shared/b.jpg"}
	private = TaggedPhoto{DeviceSerial: serial, RelPath: "private/c.jpg"}
)

type usbDetector struct{ mountPoint string }

func (d *usbDetector) DetectDevices() ([]storageutil.Device, error) {
	return []storageutil.Device{{Name: "USB Disk", MountPoint: d.mountPoint, UsbInfo: serialOnlyUsbDevice{}}}, nil
}

// serialOnlyUsbDevice implements only GetSerial; any other call panics on the
// nil embedded interface.
type serialOnlyUsbDevice struct{ storageutil.UsbDevice }

func (serialOnlyUsbDevice) GetSerial() string { return serial }

func newTagFixture(t *testing.T) tagFixture {
	t.Helper()
	ctx := context.Background()
	mountPoint := t.TempDir()
	filesDir := filepath.Join(mountPoint, "quark", "data", "files")
	for _, dir := range []string{"shared", "private"} {
		if err := os.MkdirAll(filepath.Join(filesDir, dir), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	storage := storageutil.NewStorageService(&usbDetector{mountPoint: mountPoint})
	database := dbtest.NewDB(t)
	f := tagFixture{ctx: ctx, database: database}
	for _, user := range []struct {
		name string
		id   *int64
	}{{"alice", &f.alice}, {"bob", &f.bob}} {
		created, err := database.Queries.CreateUser(ctx, db.CreateUserParams{
			Username: user.name, PasswordHash: "h", RecoveryPhraseHash: "r",
		})
		if err != nil {
			t.Fatal(err)
		}
		*user.id = created.ID
	}
	if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		DeviceSerial: serial,
		RelPath:      "shared",
		UserID:       sql.NullInt64{Int64: f.bob, Valid: true},
		Level:        accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	for _, load := range []struct {
		principal accessutil.Principal
		access    *accessutil.Access
	}{
		{accessutil.Principal{UserID: f.alice, IsAdmin: true}, &f.aliceAccess},
		{accessutil.Principal{UserID: f.bob}, &f.bobAccess},
	} {
		loaded, err := accessutil.Load(accessutil.LoadParams{
			Ctx: ctx, Database: database, Storage: storage, Principal: load.principal,
		})
		if err != nil {
			t.Fatal(err)
		}
		*load.access = loaded.Access
	}
	return f
}

func (f tagFixture) create(t *testing.T, userID int64, name string) db.PhotoTag {
	t.Helper()
	result, err := CreateTag(CreateTagParams{Ctx: f.ctx, Database: f.database, UserID: userID, Name: name})
	if err != nil {
		t.Fatalf("CreateTag(%q): %v", name, err)
	}
	return result
}

func (f tagFixture) apply(t *testing.T, params ApplyTagsParams) ApplyTagsResult {
	t.Helper()
	params.Ctx, params.Database = f.ctx, f.database
	result, err := ApplyTags(params)
	if err != nil {
		t.Fatalf("ApplyTags: %v", err)
	}
	return result
}

// ownTagsOn is the names of userID's tags on a photo.
func (f tagFixture) ownTagsOn(t *testing.T, userID int64, photo TaggedPhoto) []string {
	t.Helper()
	result, err := TagsOnPhoto(TagsOnPhotoParams{
		Ctx: f.ctx, Database: f.database, UserID: userID, Access: f.aliceAccess, Photo: photo,
	})
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, tag := range result.Tags {
		if tag.Owned {
			names = append(names, tag.Name)
		}
	}
	return names
}

func TestNormalizeName(t *testing.T) {
	for _, tc := range []struct {
		raw, name, key string
		ok             bool
	}{
		{raw: "Garden", name: "Garden", key: "garden", ok: true},
		{raw: "  Big Trees \t", name: "Big Trees", key: "big trees", ok: true},
		{raw: "Café", name: "Café", key: "café", ok: true},
		{raw: strings.Repeat("é", MaxNameLength), name: strings.Repeat("é", MaxNameLength), key: strings.Repeat("é", MaxNameLength), ok: true},
		{raw: strings.Repeat("a", MaxNameLength+1)},
		{raw: ""},
		{raw: "   "},
		{raw: "a\x00b"},
		{raw: "line\nbreak"},
		{raw: "bad\xff"},
	} {
		name, key, err := normalizeName(tc.raw)
		if !tc.ok {
			if !errors.Is(err, ErrTagInvalidName) {
				t.Errorf("normalizeName(%q) error = %v, want ErrTagInvalidName", tc.raw, err)
			}
			continue
		}
		if err != nil || name != tc.name || key != tc.key {
			t.Errorf("normalizeName(%q) = %q, %q, %v; want %q, %q", tc.raw, name, key, err, tc.name, tc.key)
		}
	}
}

func TestCreateTag(t *testing.T) {
	f := newTagFixture(t)
	tag := f.create(t, f.bob, " Garden ")
	if tag.Name != "Garden" || tag.NameKey != "garden" || tag.UserID != f.bob {
		t.Errorf("created %+v", tag)
	}

	for _, name := range []string{"Garden", "GARDEN", "garden"} {
		_, err := CreateTag(CreateTagParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Name: name})
		if !errors.Is(err, ErrNameConflict) {
			t.Errorf("CreateTag(%q) again: error = %v, want ErrNameConflict", name, err)
		}
	}
	_, err := CreateTag(CreateTagParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Name: "\x07"})
	if !errors.Is(err, ErrTagInvalidName) {
		t.Errorf("CreateTag(control) error = %v, want ErrTagInvalidName", err)
	}

	// Tags are per account: alice may have her own Garden.
	if other := f.create(t, f.alice, "garden"); other.ID == tag.ID {
		t.Errorf("alice's garden reused bob's tag %d", tag.ID)
	}
}

func TestRenameTag(t *testing.T) {
	f := newTagFixture(t)
	garden := f.create(t, f.bob, "Garden")
	trees := f.create(t, f.bob, "Trees")
	rename := func(userID, id int64, name string) (db.PhotoTag, error) {
		result, err := RenameTag(RenameTagParams{Ctx: f.ctx, Database: f.database, UserID: userID, ID: id, Name: name})
		return result, err
	}

	// Onto another tag, whatever the case, is a conflict and not a merge.
	for _, name := range []string{"Garden", "gARDEN"} {
		if _, err := rename(f.bob, trees.ID, name); !errors.Is(err, ErrNameConflict) {
			t.Errorf("rename Trees to %q: error = %v, want ErrNameConflict", name, err)
		}
	}
	// A case-only change of its own name is allowed.
	renamed, err := rename(f.bob, garden.ID, "GARDEN")
	if err != nil || renamed.Name != "GARDEN" || renamed.NameKey != "garden" {
		t.Errorf("case-only rename = %+v, %v", renamed, err)
	}
	if renamed, err = rename(f.bob, trees.ID, "Forest"); err != nil || renamed.Name != "Forest" {
		t.Errorf("rename Trees to Forest = %+v, %v", renamed, err)
	}
	// Another account's tag reads as missing, like one that never existed.
	for _, id := range []int64{trees.ID, trees.ID + 1000} {
		if _, err := rename(f.alice, id, "Mine"); !errors.Is(err, ErrTagNotFound) {
			t.Errorf("alice renaming tag %d: error = %v, want ErrTagNotFound", id, err)
		}
	}
	if _, err := rename(f.bob, trees.ID, ""); !errors.Is(err, ErrTagInvalidName) {
		t.Errorf("rename to empty: error = %v, want ErrTagInvalidName", err)
	}
}

func TestDeleteTag(t *testing.T) {
	f := newTagFixture(t)
	garden := f.create(t, f.bob, "Garden")
	f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared}, Add: []string{"Garden"}})

	err := DeleteTag(DeleteTagParams{Ctx: f.ctx, Database: f.database, UserID: f.alice, ID: garden.ID})
	if !errors.Is(err, ErrTagNotFound) {
		t.Errorf("alice deleting bob's tag: error = %v, want ErrTagNotFound", err)
	}
	if err := DeleteTag(DeleteTagParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, ID: garden.ID}); err != nil {
		t.Fatal(err)
	}
	if names := f.ownTagsOn(t, f.bob, shared); len(names) != 0 {
		t.Errorf("tags on the photo after delete = %v, want none", names)
	}
	err = DeleteTag(DeleteTagParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, ID: garden.ID})
	if !errors.Is(err, ErrTagNotFound) {
		t.Errorf("deleting twice: error = %v, want ErrTagNotFound", err)
	}
}

func TestApplyTags_AddsAndRemovesInOneCall(t *testing.T) {
	f := newTagFixture(t)
	garden := f.create(t, f.bob, "Garden")
	first := f.apply(t, ApplyTagsParams{
		UserID: f.bob, Access: f.bobAccess,
		Photos: []TaggedPhoto{shared, shared2, {DeviceSerial: serial, RelPath: "/shared/a.jpg"}},
		Add:    []string{"garden", "Summer", "SUMMER"},
	})
	if first.Updated != 2 || first.Skipped != 0 {
		t.Errorf("updated %d, skipped %d; want 2, 0", first.Updated, first.Skipped)
	}
	if len(first.Added) != 2 || first.Added[0].ID != garden.ID || first.Added[1].Name != "Summer" {
		t.Errorf("added = %+v, want Garden then a new Summer", first.Added)
	}
	if len(first.Created) != 1 || first.Created[0].Name != "Summer" {
		t.Errorf("created = %+v, want only Summer", first.Created)
	}

	f.apply(t, ApplyTagsParams{
		UserID: f.bob, Access: f.bobAccess,
		Photos: []TaggedPhoto{shared},
		Add:    []string{"Beach"},
		Remove: []int64{garden.ID},
	})
	if got := strings.Join(f.ownTagsOn(t, f.bob, shared), ","); got != "Beach,Summer" {
		t.Errorf("tags on a.jpg = %q, want Beach,Summer", got)
	}
	if got := strings.Join(f.ownTagsOn(t, f.bob, shared2), ","); got != "Garden,Summer" {
		t.Errorf("tags on b.jpg = %q, want Garden,Summer", got)
	}
}

func TestApplyTags_SkipsUnreadablePhotos(t *testing.T) {
	f := newTagFixture(t)
	result := f.apply(t, ApplyTagsParams{
		UserID: f.bob, Access: f.bobAccess,
		Photos: []TaggedPhoto{shared, private, {DeviceSerial: "UNPLUGGED", RelPath: "x.jpg"}},
		Add:    []string{"Garden"},
	})
	if result.Updated != 1 || result.Skipped != 2 {
		t.Errorf("updated %d, skipped %d; want 1, 2", result.Updated, result.Skipped)
	}
	if names := f.ownTagsOn(t, f.bob, private); len(names) != 0 {
		t.Errorf("bob tagged a photo he cannot read: %v", names)
	}
}

func TestApplyTags_AnotherAccountsTagRollsBack(t *testing.T) {
	f := newTagFixture(t)
	hers := f.create(t, f.alice, "Hers")
	_, err := ApplyTags(ApplyTagsParams{
		Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess,
		Photos: []TaggedPhoto{shared},
		Add:    []string{"New"},
		Remove: []int64{hers.ID},
	})
	if !errors.Is(err, ErrTagNotFound) {
		t.Fatalf("error = %v, want ErrTagNotFound", err)
	}
	listed, err := ListTags(ListTagsParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess})
	if err != nil || len(listed.Tags) != 0 {
		t.Errorf("bob's tags after the failed call = %+v, %v; want none", listed.Tags, err)
	}
}

func TestApplyTags_Limits(t *testing.T) {
	f := newTagFixture(t)
	photos := make([]TaggedPhoto, MaxPhotosPerApply+1)
	for i := range photos {
		photos[i] = TaggedPhoto{DeviceSerial: serial, RelPath: fmt.Sprintf("shared/%d.jpg", i)}
	}
	_, err := ApplyTags(ApplyTagsParams{
		Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess, Photos: photos, Add: []string{"A"},
	})
	if !errors.Is(err, ErrTagTooManyPhotos) {
		t.Errorf("%d photos: error = %v, want ErrTagTooManyPhotos", len(photos), err)
	}
	f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: photos[:MaxPhotosPerApply], Add: []string{"A"}})

	for i := 1; i < MaxTagsPerAccount; i++ {
		if _, err := f.database.Queries.CreatePhotoTag(f.ctx, db.CreatePhotoTagParams{
			UserID: f.bob, Name: fmt.Sprintf("t%d", i), NameKey: fmt.Sprintf("t%d", i),
		}); err != nil {
			t.Fatal(err)
		}
	}
	_, err = CreateTag(CreateTagParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Name: "One more"})
	if !errors.Is(err, ErrTooManyTags) {
		t.Errorf("CreateTag past the limit: error = %v, want ErrTooManyTags", err)
	}
	_, err = ApplyTags(ApplyTagsParams{
		Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared}, Add: []string{"One more"},
	})
	if !errors.Is(err, ErrTooManyTags) {
		t.Errorf("ApplyTags creating past the limit: error = %v, want ErrTooManyTags", err)
	}
	// Existing tags still apply at the limit, and the limit is per account.
	f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared}, Add: []string{"t1"}})
	f.create(t, f.alice, "One more")
}

func TestListTags_CountsOnlyReadablePhotos(t *testing.T) {
	f := newTagFixture(t)
	garden := f.create(t, f.bob, "Garden")
	f.create(t, f.bob, "empty")
	f.create(t, f.alice, "Hers")
	f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared, shared2}, Add: []string{"Garden"}})
	// Bob tagged private/c.jpg while he could read it; he no longer can.
	if err := f.database.Queries.AddPhotoTagItem(f.ctx, db.AddPhotoTagItemParams{
		TagID: garden.ID, DeviceSerial: private.DeviceSerial, RelPath: private.RelPath,
	}); err != nil {
		t.Fatal(err)
	}

	listed, err := ListTags(ListTagsParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess})
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, tag := range listed.Tags {
		got = append(got, fmt.Sprintf("%s=%d", tag.Tag.Name, tag.Count))
	}
	if strings.Join(got, ",") != "empty=0,Garden=2" {
		t.Errorf("bob's tags = %v, want [empty=0 Garden=2]", got)
	}
}

func TestTagsOnPhoto(t *testing.T) {
	f := newTagFixture(t)
	f.apply(t, ApplyTagsParams{UserID: f.alice, Access: f.aliceAccess, Photos: []TaggedPhoto{shared, private}, Add: []string{"Family"}})
	f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared}, Add: []string{"Beach"}})

	result, err := TagsOnPhoto(TagsOnPhotoParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess, Photo: shared})
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, tag := range result.Tags {
		got = append(got, fmt.Sprintf("%s/%s/%t", tag.Name, tag.Username, tag.Owned))
	}
	if strings.Join(got, ",") != "Beach/bob/true,Family/alice/false" {
		t.Errorf("tags bob sees = %v", got)
	}

	_, err = TagsOnPhoto(TagsOnPhotoParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess, Photo: private})
	if !errors.Is(err, ErrTagNotFound) {
		t.Errorf("unreadable photo: error = %v, want ErrTagNotFound", err)
	}
}

func TestFilterKeys_RequiresEveryTag(t *testing.T) {
	f := newTagFixture(t)
	f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared, shared2}, Add: []string{"Garden"}})
	result := f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared}, Add: []string{"Summer"}})
	summer := result.Added[0]
	garden := f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Add: []string{"Garden"}}).Added[0]
	// Alice's tag on the same photo is not bob's filter.
	hers := f.apply(t, ApplyTagsParams{UserID: f.alice, Access: f.aliceAccess, Photos: []TaggedPhoto{shared2}, Add: []string{"Summer"}}).Added[0]

	keys := func(userID int64, ids ...int64) (map[TaggedPhoto]struct{}, error) {
		result, err := FilterKeys(FilterKeysParams{Ctx: f.ctx, Database: f.database, UserID: userID, TagIDs: ids})
		return result.Keys, err
	}
	for _, tc := range []struct {
		ids  []int64
		want []TaggedPhoto
	}{
		{ids: []int64{garden.ID}, want: []TaggedPhoto{shared, shared2}},
		{ids: []int64{garden.ID, summer.ID}, want: []TaggedPhoto{shared}},
		{ids: []int64{summer.ID, garden.ID, summer.ID}, want: []TaggedPhoto{shared}},
		{ids: nil, want: nil},
	} {
		got, err := keys(f.bob, tc.ids...)
		if err != nil {
			t.Fatal(err)
		}
		if len(got) != len(tc.want) {
			t.Errorf("FilterKeys(%v) = %v, want %v", tc.ids, got, tc.want)
		}
		for _, photo := range tc.want {
			if _, ok := got[photo]; !ok {
				t.Errorf("FilterKeys(%v) is missing %v", tc.ids, photo)
			}
		}
	}
	if _, err := keys(f.bob, garden.ID, hers.ID); !errors.Is(err, ErrTagNotFound) {
		t.Errorf("filter on alice's tag: error = %v, want ErrTagNotFound", err)
	}
}

// TestTaggedWithAny matches any named tag, ignoring case, among the caller's
// own tags only.
func TestTaggedWithAny(t *testing.T) {
	f := newTagFixture(t)
	f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared}, Add: []string{"Garden"}})
	f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared2}, Add: []string{"Summer"}})
	// Alice's Garden on private/c.jpg is not bob's.
	f.apply(t, ApplyTagsParams{UserID: f.alice, Access: f.aliceAccess, Photos: []TaggedPhoto{private}, Add: []string{"Garden"}})

	for _, tc := range []struct {
		names []string
		want  []TaggedPhoto
	}{
		{names: []string{"garden"}, want: []TaggedPhoto{shared}},
		{names: []string{" GARDEN ", "summer"}, want: []TaggedPhoto{shared, shared2}},
		{names: []string{"Winter"}, want: nil},
		{names: nil, want: nil},
	} {
		result, err := TaggedWithAny(TaggedWithAnyParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Names: tc.names})
		if err != nil {
			t.Fatal(err)
		}
		if len(result.Photos) != len(tc.want) {
			t.Errorf("TaggedWithAny(%q) = %v, want %v", tc.names, result.Photos, tc.want)
		}
		for _, photo := range tc.want {
			if _, ok := result.Photos[photo]; !ok {
				t.Errorf("TaggedWithAny(%q) is missing %v", tc.names, photo)
			}
		}
	}
}

func TestNilDatabase(t *testing.T) {
	f := newTagFixture(t)
	badDBs := []struct {
		name string
		db   *db.DatabaseSqlc
	}{
		{"nil", nil},
		{"empty", &db.DatabaseSqlc{}},
		{"nil queries", &db.DatabaseSqlc{Db: f.database.Db}},
		{"nil sql.DB", &db.DatabaseSqlc{Queries: f.database.Queries}},
	}
	for _, tc := range badDBs {
		t.Run(tc.name, func(t *testing.T) {
			if _, err := CreateTag(CreateTagParams{Ctx: f.ctx, Database: tc.db, UserID: f.bob, Name: "Garden"}); !errors.Is(err, accessutil.ErrNoDatabase) {
				t.Errorf("CreateTag: error = %v, want accessutil.ErrNoDatabase", err)
			}
			if _, err := RenameTag(RenameTagParams{Ctx: f.ctx, Database: tc.db, UserID: f.bob, ID: 1, Name: "Forest"}); !errors.Is(err, accessutil.ErrNoDatabase) {
				t.Errorf("RenameTag: error = %v, want accessutil.ErrNoDatabase", err)
			}
			if err := DeleteTag(DeleteTagParams{Ctx: f.ctx, Database: tc.db, UserID: f.bob, ID: 1}); !errors.Is(err, accessutil.ErrNoDatabase) {
				t.Errorf("DeleteTag: error = %v, want accessutil.ErrNoDatabase", err)
			}
			if _, err := ListTags(ListTagsParams{Ctx: f.ctx, Database: tc.db, UserID: f.bob, Access: f.bobAccess}); !errors.Is(err, accessutil.ErrNoDatabase) {
				t.Errorf("ListTags: error = %v, want accessutil.ErrNoDatabase", err)
			}
			if _, err := ApplyTags(ApplyTagsParams{Ctx: f.ctx, Database: tc.db, UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared}, Add: []string{"Garden"}}); !errors.Is(err, accessutil.ErrNoDatabase) {
				t.Errorf("ApplyTags: error = %v, want accessutil.ErrNoDatabase", err)
			}
			if _, err := TagsOnPhoto(TagsOnPhotoParams{Ctx: f.ctx, Database: tc.db, UserID: f.bob, Access: f.bobAccess, Photo: shared}); !errors.Is(err, accessutil.ErrNoDatabase) {
				t.Errorf("TagsOnPhoto: error = %v, want accessutil.ErrNoDatabase", err)
			}
			if _, err := FilterKeys(FilterKeysParams{Ctx: f.ctx, Database: tc.db, UserID: f.bob, TagIDs: []int64{1}}); !errors.Is(err, accessutil.ErrNoDatabase) {
				t.Errorf("FilterKeys: error = %v, want accessutil.ErrNoDatabase", err)
			}
		})
	}
}

func TestInvalidPhotoPaths(t *testing.T) {
	f := newTagFixture(t)
	badPaths := []string{
		"",
		"/",
		".",
		"..",
		storageutil.TrashPathPrefix + "/a.jpg",
		"shared/" + storageutil.OriginalsDirName + "/a.jpg",
		"shared/" + storageutil.VersionsDirName + "/a.jpg",
		"shared/" + storageutil.WriteTempPrefix + "tmp",
	}
	// ApplyTags skips every invalid path even for an admin and stores nothing.
	for _, rel := range badPaths {
		res := f.apply(t, ApplyTagsParams{
			UserID: f.alice, Access: f.aliceAccess,
			Photos: []TaggedPhoto{{DeviceSerial: serial, RelPath: rel}},
			Add:    []string{"Garden"},
		})
		if res.Updated != 0 || res.Skipped != 1 {
			t.Errorf("ApplyTags(%q): updated=%d skipped=%d, want 0, 1", rel, res.Updated, res.Skipped)
		}
	}
	items, err := f.database.Queries.ListPhotoTagItems(f.ctx, f.alice)
	if err != nil {
		t.Fatal(err)
	}
	if len(items) != 0 {
		t.Fatalf("stored tag items for invalid paths = %+v, want none", items)
	}

	// Even if invalid rows already exist in the database, ListTags does not count
	// them and TagsOnPhoto answers ErrTagNotFound.
	garden := f.apply(t, ApplyTagsParams{UserID: f.alice, Access: f.aliceAccess, Photos: []TaggedPhoto{shared}, Add: []string{"Garden"}}).Added[0]
	for _, rel := range badPaths {
		if err := f.database.Queries.AddPhotoTagItem(f.ctx, db.AddPhotoTagItemParams{
			TagID: garden.ID, DeviceSerial: serial, RelPath: rel,
		}); err != nil {
			t.Fatal(err)
		}
		if _, err := TagsOnPhoto(TagsOnPhotoParams{
			Ctx: f.ctx, Database: f.database, UserID: f.alice, Access: f.aliceAccess,
			Photo: TaggedPhoto{DeviceSerial: serial, RelPath: rel},
		}); !errors.Is(err, ErrTagNotFound) {
			t.Errorf("TagsOnPhoto(%q): error = %v, want ErrTagNotFound", rel, err)
		}
	}
	listed, err := ListTags(ListTagsParams{Ctx: f.ctx, Database: f.database, UserID: f.alice, Access: f.aliceAccess})
	if err != nil {
		t.Fatal(err)
	}
	if len(listed.Tags) != 1 || listed.Tags[0].Count != 1 {
		t.Errorf("ListTags counts with invalid rows = %+v, want single tag with count 1", listed.Tags)
	}
}

func TestVisibility(t *testing.T) {
	f := newTagFixture(t)
	normal := TaggedPhoto{DeviceSerial: serial, RelPath: "shared/normal.jpg"}
	archived := TaggedPhoto{DeviceSerial: serial, RelPath: "shared/archived.jpg"}
	hidden := TaggedPhoto{DeviceSerial: serial, RelPath: "shared/hidden.jpg"}

	mark := func(state string, photo TaggedPhoto) {
		t.Helper()
		if _, err := visibilityutil.MarkPhotos(visibilityutil.MarkPhotosParams{
			Ctx: f.ctx, Queries: f.database.Queries, UserID: f.bob,
			State: state, Marked: true,
			Photos: []visibilityutil.Photo{{Serial: photo.DeviceSerial, RelPath: photo.RelPath}},
		}); err != nil {
			t.Fatal(err)
		}
	}
	mark(visibilityutil.StateArchived, archived)
	mark(visibilityutil.StatePrivate, hidden)

	loadView := func(unlocked bool) visibilityutil.View {
		t.Helper()
		res, err := visibilityutil.Load(visibilityutil.LoadParams{
			Ctx: f.ctx, Queries: f.database.Queries, UserID: f.bob, Unlocked: unlocked,
		})
		if err != nil {
			t.Fatal(err)
		}
		return res.View
	}
	lockedView := loadView(false)
	unlockedView := loadView(true)

	// ApplyTags with a locked private collection tags normal and archived photos
	// and skips the locked private photo.
	lockedApply := f.apply(t, ApplyTagsParams{
		UserID: f.bob, Access: f.bobAccess, Visibility: lockedView,
		Photos: []TaggedPhoto{normal, archived, hidden},
		Add:    []string{"Garden"},
	})
	if lockedApply.Updated != 2 || lockedApply.Skipped != 1 {
		t.Fatalf("locked ApplyTags: updated=%d skipped=%d, want 2, 1", lockedApply.Updated, lockedApply.Skipped)
	}
	if names := f.ownTagsOn(t, f.bob, hidden); len(names) != 0 {
		t.Errorf("locked ApplyTags mutated private photo: %v", names)
	}

	// Unlocking the private collection lets ApplyTags tag the private photo.
	unlockedApply := f.apply(t, ApplyTagsParams{
		UserID: f.bob, Access: f.bobAccess, Visibility: unlockedView,
		Photos: []TaggedPhoto{hidden},
		Add:    []string{"Garden"},
	})
	if unlockedApply.Updated != 1 || unlockedApply.Skipped != 0 {
		t.Fatalf("unlocked ApplyTags: updated=%d skipped=%d, want 1, 0", unlockedApply.Updated, unlockedApply.Skipped)
	}

	// Locking again prevents removing tags from the private photo too.
	gardenID := lockedApply.Added[0].ID
	lockedRemove := f.apply(t, ApplyTagsParams{
		UserID: f.bob, Access: f.bobAccess, Visibility: lockedView,
		Photos: []TaggedPhoto{hidden},
		Remove: []int64{gardenID},
	})
	if lockedRemove.Updated != 0 || lockedRemove.Skipped != 1 {
		t.Fatalf("locked remove: updated=%d skipped=%d, want 0, 1", lockedRemove.Updated, lockedRemove.Skipped)
	}
	if got := strings.Join(f.ownTagsOn(t, f.bob, hidden), ","); got != "Garden" {
		t.Errorf("locked remove changed private photo tags to %q, want Garden", got)
	}

	// ListTags counts only library photos (neither archived nor private, whether
	// the private collection is locked or unlocked). The zero View hides nothing.
	for _, tc := range []struct {
		name string
		view visibilityutil.View
		want int64
	}{
		{"locked", lockedView, 1},
		{"unlocked", unlockedView, 1},
		{"zero", visibilityutil.View{}, 3},
	} {
		listed, err := ListTags(ListTagsParams{
			Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess, Visibility: tc.view,
		})
		if err != nil {
			t.Fatalf("ListTags(%s): %v", tc.name, err)
		}
		if len(listed.Tags) != 1 || listed.Tags[0].Count != tc.want {
			t.Errorf("ListTags(%s) = %+v, want count %d", tc.name, listed.Tags, tc.want)
		}
	}

	// TagsOnPhoto refuses a locked private photo, allows an unlocked private
	// photo, and allows archived and normal photos.
	if _, err := TagsOnPhoto(TagsOnPhotoParams{
		Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess, Visibility: lockedView, Photo: hidden,
	}); !errors.Is(err, ErrTagNotFound) {
		t.Errorf("TagsOnPhoto(locked private): error = %v, want ErrTagNotFound", err)
	}
	for _, tc := range []struct {
		name  string
		view  visibilityutil.View
		photo TaggedPhoto
	}{
		{"unlocked private", unlockedView, hidden},
		{"archived", lockedView, archived},
		{"normal", lockedView, normal},
		{"zero view on private", visibilityutil.View{}, hidden},
	} {
		res, err := TagsOnPhoto(TagsOnPhotoParams{
			Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess, Visibility: tc.view, Photo: tc.photo,
		})
		if err != nil || len(res.Tags) != 1 || res.Tags[0].Name != "Garden" {
			t.Errorf("TagsOnPhoto(%s) = %+v, %v; want [Garden]", tc.name, res.Tags, err)
		}
	}
}

func TestApplyTags_TooManyTagsRollsBackFirstCreatedTag(t *testing.T) {
	f := newTagFixture(t)
	if err := db.InTx(f.ctx, f.database.Db, func(q db.Querier) error {
		for i := range MaxTagsPerAccount - 1 {
			if _, err := q.CreatePhotoTag(f.ctx, db.CreatePhotoTagParams{
				UserID: f.bob, Name: fmt.Sprintf("t%d", i), NameKey: fmt.Sprintf("t%d", i),
			}); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}

	_, err := ApplyTags(ApplyTagsParams{
		Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess,
		Photos: []TaggedPhoto{shared},
		Add:    []string{"FirstNew", "SecondOverLimit"},
	})
	if !errors.Is(err, ErrTooManyTags) {
		t.Fatalf("error = %v, want ErrTooManyTags", err)
	}
	listed, err := ListTags(ListTagsParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess})
	if err != nil {
		t.Fatal(err)
	}
	if len(listed.Tags) != MaxTagsPerAccount-1 {
		t.Fatalf("bob has %d tags after rollback, want %d", len(listed.Tags), MaxTagsPerAccount-1)
	}
	for _, tag := range listed.Tags {
		if tag.Tag.Name == "FirstNew" {
			t.Errorf("FirstNew was not rolled back")
		}
	}
	if names := f.ownTagsOn(t, f.bob, shared); len(names) != 0 {
		t.Errorf("tags on photo after rollback = %v, want none", names)
	}
}

type conflictOnceQuerier struct {
	db.Querier
	conflictKey string
}

func (q conflictOnceQuerier) CreatePhotoTag(ctx context.Context, arg db.CreatePhotoTagParams) (db.PhotoTag, error) {
	if arg.NameKey == q.conflictKey {
		if _, err := q.Querier.CreatePhotoTag(ctx, arg); err != nil {
			return db.PhotoTag{}, err
		}
		return q.Querier.CreatePhotoTag(ctx, arg)
	}
	return q.Querier.CreatePhotoTag(ctx, arg)
}

func TestApplyTags_RetriesOnConcurrentNameConflict(t *testing.T) {
	f := newTagFixture(t)
	origInTx := inTx
	t.Cleanup(func() { inTx = origInTx })

	var attempts int
	var winner db.PhotoTag
	inTx = func(ctx context.Context, sqlDB *sql.DB, fn func(db.Querier) error) error {
		attempts++
		if attempts == 1 {
			err := origInTx(ctx, sqlDB, func(q db.Querier) error {
				return fn(conflictOnceQuerier{Querier: q, conflictKey: "summer"})
			})
			// Simulate the concurrent transaction that committed "Summer" before
			// attempt 1's insert ran.
			winner = f.create(t, f.bob, "Summer")
			return err
		}
		return origInTx(ctx, sqlDB, fn)
	}

	res := f.apply(t, ApplyTagsParams{
		UserID: f.bob, Access: f.bobAccess,
		Photos: []TaggedPhoto{shared},
		Add:    []string{"First", "Summer"},
	})
	if attempts != 2 {
		t.Fatalf("tx attempts = %d, want 2", attempts)
	}
	if res.Updated != 1 || res.Skipped != 0 {
		t.Errorf("updated=%d skipped=%d, want 1, 0", res.Updated, res.Skipped)
	}
	if len(res.Added) != 2 || res.Added[0].Name != "First" || res.Added[1].ID != winner.ID {
		t.Errorf("added = %+v, want [First, Summer(%d)]", res.Added, winner.ID)
	}
	if len(res.Created) != 1 || res.Created[0].Name != "First" {
		t.Errorf("created = %+v, want only [First]", res.Created)
	}
	if got := strings.Join(f.ownTagsOn(t, f.bob, shared), ","); got != "First,Summer" {
		t.Errorf("tags on photo = %q, want First,Summer", got)
	}
}

func TestApplyTags_ConcurrentCreateSameTag(t *testing.T) {
	f := newTagFixture(t)
	photos := []TaggedPhoto{shared, shared2}
	errs := make(chan error, len(photos))
	var wg sync.WaitGroup
	for _, photo := range photos {
		wg.Add(1)
		go func(p TaggedPhoto) {
			defer wg.Done()
			_, err := ApplyTags(ApplyTagsParams{
				Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess,
				Photos: []TaggedPhoto{p},
				Add:    []string{"Concurrent"},
			})
			errs <- err
		}(photo)
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Errorf("concurrent ApplyTags failed: %v", err)
		}
	}
	listed, err := ListTags(ListTagsParams{Ctx: f.ctx, Database: f.database, UserID: f.bob, Access: f.bobAccess})
	if err != nil {
		t.Fatal(err)
	}
	if len(listed.Tags) != 1 || listed.Tags[0].Tag.Name != "Concurrent" || listed.Tags[0].Count != 2 {
		t.Errorf("tags after concurrent ApplyTags = %+v, want [Concurrent=2]", listed.Tags)
	}
}

func TestFilter(t *testing.T) {
	f := newTagFixture(t)
	garden := f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared, shared2}, Add: []string{"Garden"}}).Added[0]
	summer := f.apply(t, ApplyTagsParams{UserID: f.bob, Access: f.bobAccess, Photos: []TaggedPhoto{shared}, Add: []string{"Summer"}}).Added[0]
	hers := f.apply(t, ApplyTagsParams{UserID: f.alice, Access: f.aliceAccess, Photos: []TaggedPhoto{shared2}, Add: []string{"Hers"}}).Added[0]
	// Bob favorites shared2, alice favorites shared: only bob's count for bob.
	for _, fav := range []db.AddFavoriteParams{
		{UserID: f.bob, DeviceSerial: serial, RelPath: shared2.RelPath},
		{UserID: f.alice, DeviceSerial: serial, RelPath: shared.RelPath},
	} {
		if err := f.database.Queries.AddFavorite(f.ctx, fav); err != nil {
			t.Fatal(err)
		}
	}

	filter := func(params FilterParams) (FilterResult, error) {
		params.Ctx, params.Database, params.UserID = f.ctx, f.database, f.bob
		return Filter(params)
	}
	if result, err := Filter(FilterParams{}); err != nil || result.Keep != nil {
		t.Fatalf("no filter, no database = %v, %v; want a nil Keep and no error", result.Keep != nil, err)
	}
	for _, tc := range []struct {
		name   string
		params FilterParams
		want   []TaggedPhoto
	}{
		{"one tag", FilterParams{TagIDs: []int64{garden.ID}}, []TaggedPhoto{shared, shared2}},
		{"two tags", FilterParams{TagIDs: []int64{garden.ID, summer.ID}}, []TaggedPhoto{shared}},
		{"favorite", FilterParams{Favorite: true}, []TaggedPhoto{shared2}},
		{"tag and favorite", FilterParams{TagIDs: []int64{summer.ID}, Favorite: true}, nil},
	} {
		result, err := filter(tc.params)
		if err != nil {
			t.Fatalf("%s: %v", tc.name, err)
		}
		for _, photo := range []TaggedPhoto{shared, shared2, private} {
			want := slices.Contains(tc.want, photo)
			if got := result.Keep(photo.DeviceSerial, photo.RelPath); got != want {
				t.Errorf("%s: Keep(%s) = %v, want %v", tc.name, photo.RelPath, got, want)
			}
		}
		// A listing's path with a leading slash is the same photo.
		if len(tc.want) > 0 && !result.Keep(tc.want[0].DeviceSerial, "/"+tc.want[0].RelPath) {
			t.Errorf("%s: Keep(/%s) = false, want true", tc.name, tc.want[0].RelPath)
		}
	}
	if _, err := filter(FilterParams{TagIDs: []int64{hers.ID}}); !errors.Is(err, ErrTagNotFound) {
		t.Errorf("filter on alice's tag: error = %v, want ErrTagNotFound", err)
	}
}

func TestParseTagIDs(t *testing.T) {
	if ids, err := ParseTagIDs([]string{"3", "7"}); err != nil || !slices.Equal(ids, []int64{3, 7}) {
		t.Errorf("ParseTagIDs(3, 7) = %v, %v", ids, err)
	}
	for _, raw := range []string{"x", "0", "-1", ""} {
		if _, err := ParseTagIDs([]string{raw}); !errors.Is(err, ErrTagNotFound) {
			t.Errorf("ParseTagIDs(%q) error = %v, want ErrTagNotFound", raw, err)
		}
	}
}
