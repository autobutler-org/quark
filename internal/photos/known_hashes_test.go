package photos_test

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"os"
	"path"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

func contentHash(s string) string {
	sum := sha256.Sum256([]byte(s))
	return hex.EncodeToString(sum[:])
}

// A phone asks which of its photos the Quark already holds (#4161). The
// answer is the hashes stored for a photo the caller can read, in the order
// asked and each once.
func TestKnownHashes_ReturnsTheStoredOnesInTheOrderAsked(t *testing.T) {
	database := dbtest.NewDB(t)
	beach, hike, missing := contentHash("beach"), contentHash("hike"), contentHash("missing")
	seedHashes(t, database.Queries, []hashRow{
		{"", "trip/beach.jpg", "", beach},
		{"", "trip/beach copy.jpg", "", beach},
		{"USB", "hike.jpg", "", hike},
		{"", "no content hash.jpg", "00000000000000ff", ""},
	})

	result, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t),
		Hashes: []string{hike, missing, beach, hike},
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{hike, beach}; !reflect.DeepEqual(result, want) {
		t.Errorf("Known = %v, want %v", result, want)
	}
}

func TestKnownHashes_NoHashesIsAnEmptyList(t *testing.T) {
	database := dbtest.NewDB(t)
	result, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t),
	})
	if err != nil {
		t.Fatal(err)
	}
	if result == nil || len(result) != 0 {
		t.Errorf("Known = %#v, want an empty, non-nil list", result)
	}
}

// A hash stored only for a photo the caller cannot read is not known to them,
// or the answer would tell one account what another holds.
func TestKnownHashes_LeavesOutWhatTheCallerCannotRead(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	database := dbtest.NewDB(t)
	svc := storageutil.NewStorageService(internalDevice{})
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "bob", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		RelPath: "shared",
		UserID:  sql.NullInt64{Int64: user.ID, Valid: true},
		Level:   accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	member, err := accessutil.Load(accessutil.LoadParams{
		Ctx: ctx, Database: database, Storage: svc, Principal: accessutil.Principal{UserID: user.ID},
	})
	if err != nil {
		t.Fatal(err)
	}

	mine, theirs, both := contentHash("mine"), contentHash("theirs"), contentHash("both")
	seedHashes(t, database.Queries, []hashRow{
		{"", "shared/mine.jpg", "", mine},
		{"", "private/theirs.jpg", "", theirs},
		{"", "private/both.jpg", "", both},
		{"", "shared/both.jpg", "", both},
	})
	asked := []string{mine, theirs, both}

	for name, tc := range map[string]struct {
		access accessutil.Access
		want   []string
	}{
		"admin":  {systemAccess(t), []string{mine, theirs, both}},
		"member": {member.Access, []string{mine, both}},
	} {
		t.Run(name, func(t *testing.T) {
			result, err := photos.KnownHashes(photos.KnownHashesParams{
				Ctx: ctx, Queries: database.Queries, Access: tc.access, Hashes: asked,
			})
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(result, tc.want) {
				t.Errorf("Known = %v, want %v", result, tc.want)
			}
		})
	}
}

// A photo in the trash, or one whose file is gone, is not a copy the Quark
// holds: a phone told otherwise could delete the only one left.
func TestKnownHashes_LeavesOutTrashedAndMissingPhotos(t *testing.T) {
	database := dbtest.NewDB(t)
	kept, trashed, gone := contentHash("kept"), contentHash("trashed"), contentHash("gone")
	seedHashes(t, database.Queries, []hashRow{
		{"", "kept.jpg", "", kept},
		{"", ".trash/1_trashed.jpg/trashed.jpg", "", trashed},
		{"", "gone.jpg", "", gone},
	})

	result, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t),
		Hashes: []string{kept, trashed, gone},
		Exists: func(_, relPath string) bool { return relPath != "gone.jpg" },
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{kept}; !reflect.DeepEqual(result, want) {
		t.Errorf("Known = %v, want %v", result, want)
	}
}

func TestKnownHashes_RejectsTooManyOrMalformedHashes(t *testing.T) {
	database := dbtest.NewDB(t)
	valid := contentHash("photo")
	tooMany := make([]string, photos.MaxKnownHashes+1)
	for i := range tooMany {
		tooMany[i] = valid
	}
	atTheLimit := tooMany[:photos.MaxKnownHashes]

	for name, hashes := range map[string][]string{
		"too many":      tooMany,
		"uppercase hex": {strings.ToUpper(valid)},
		"too short":     {valid[:63]},
		"too long":      {valid + "0"},
		"not hex":       {strings.Repeat("z", 64)},
		"empty":         {valid, ""},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := photos.KnownHashes(photos.KnownHashesParams{
				Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t), Hashes: hashes,
			})
			if !errors.Is(err, photos.ErrInvalidHashes) {
				t.Errorf("err = %v, want ErrInvalidHashes", err)
			}
		})
	}

	if _, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t), Hashes: atTheLimit,
	}); err != nil {
		t.Errorf("%d hashes: %v, want no error", len(atTheLimit), err)
	}
}

// BackfillHashes indexes videos (including Live Photo companions) with their
// SHA-256 content hashes so KnownHashes finds both photos and videos (#4736),
// while videos stay out of perceptual and exact duplicate photo groups.
func TestKnownHashes_IncludesBackfilledVideosAndLiveCompanions(t *testing.T) {
	clip, err := os.ReadFile(videoFixture)
	if err != nil {
		t.Fatal(err)
	}
	photo := photoJPEG(t, 1)
	liveStill := photoJPEG(t, 2)
	liveVideo := append([]byte(nil), clip...)
	liveVideo[len(liveVideo)-1] ^= 0xff

	params := backfillLibrary(t, map[string][]byte{
		"trip/photo.jpg": photo,
		"trip/clip.mp4":  clip,
		"trip/dup.mp4":   clip,
		"trip/IMG_1.jpg": liveStill,
		"trip/IMG_1.MOV": liveVideo,
	})

	res, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if res.Scanned != 2 || res.Hashed != 2 || res.Videos != 3 {
		t.Fatalf("backfill = %+v, want 2 scanned/hashed photos and 3 videos", res)
	}

	photoSum := sha256.Sum256(photo)
	clipSum := sha256.Sum256(clip)
	liveStillSum := sha256.Sum256(liveStill)
	liveVideoSum := sha256.Sum256(liveVideo)
	want := []string{
		hex.EncodeToString(photoSum[:]),
		hex.EncodeToString(clipSum[:]),
		hex.EncodeToString(liveStillSum[:]),
		hex.EncodeToString(liveVideoSum[:]),
	}
	got, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: params.Ctx, Queries: params.Queries, Access: systemAccess(t),
		Hashes: want,
		Exists: photos.ExistsIn(params.Ctx, params.Registry),
	})
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("Known = %v, want %v", got, want)
	}

	if groups := listGroups(t, photos.ListDuplicatesParams{
		Ctx: params.Ctx, Queries: params.Queries, Threshold: 0, Access: systemAccess(t),
	}); len(groups) != 0 {
		t.Errorf("duplicate groups = %v, want videos excluded", groups)
	}
	for videoPath := range map[string]bool{"trip/clip.mp4": true, "trip/dup.mp4": true, "trip/IMG_1.MOV": true} {
		if _, ok := hashRows(t, params.Queries)[videoPath]; ok {
			t.Errorf("%s has a dHash, want none", videoPath)
		}
	}

	again, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if again != (photos.BackfillHashesResult{Scanned: 2}) {
		t.Fatalf("second pass = %+v, want nothing left to hash or read", again)
	}
}

// A video row with media kinds already stored (without a content hash) gains
// its content hash on backfill while keeping its kinds and dimensions, and a
// video row with only a content hash (from upload) gains its kinds while
// keeping its content hash.
func TestBackfillHashes_MergesVideoContentHashAndKinds(t *testing.T) {
	clip, err := os.ReadFile(videoFixture)
	if err != nil {
		t.Fatal(err)
	}
	params := backfillLibrary(t, map[string][]byte{
		"kinds-only.mp4": clip,
		"hash-only.mp4":  clip,
	})
	if err := params.Queries.UpsertPhotoHash(params.Ctx, db.UpsertPhotoHashParams{
		DeviceSerial: "USB-PHOTOS",
		RelPath:      "kinds-only.mp4",
		MediaKinds:   sql.NullInt64{Int64: int64(photos.MediaKindVideo), Valid: true},
		Width:        sql.NullInt64{Int64: 64, Valid: true},
		Height:       sql.NullInt64{Int64: 48, Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	clipSum := sha256.Sum256(clip)
	clipHex := hex.EncodeToString(clipSum[:])
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx: params.Ctx, Queries: params.Queries,
		Serial: "USB-PHOTOS", RelPath: "hash-only.mp4", ContentHash: clipHex,
	}); err != nil {
		t.Fatal(err)
	}

	res, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if res.Videos != 2 {
		t.Fatalf("backfill videos = %d, want 2", res.Videos)
	}
	states, err := params.Queries.ListPhotoHashStates(params.Ctx)
	if err != nil {
		t.Fatal(err)
	}
	byPath := map[string]db.ListPhotoHashStatesRow{}
	for _, s := range states {
		byPath[s.RelPath] = s
	}
	for _, p := range []string{"kinds-only.mp4", "hash-only.mp4"} {
		st := byPath[p]
		if !st.HasContentHash || !st.KindsChecked || !st.SizeChecked {
			t.Errorf("%s state = %+v, want content hash, kinds, and size", p, st)
		}
	}
}

func TestStoreContentHash_FiltersAndReplacesStaleMetadata(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	fsys := vfstest.NewMemVFS("files")
	if err := photos.MarkDocumentMedia(ctx, fsys, "Deck_media"); err != nil {
		t.Fatal(err)
	}

	photoHash := contentHash("photo")
	videoHash := contentHash("video")
	newHash := contentHash("replaced-photo")
	for _, tc := range []struct {
		path string
		hash string
	}{
		{"/trip//photo.jpg", photoHash},
		{"trip/clip.mp4", videoHash},
		{"notes.txt", contentHash("notes")},
		{".trash/1_gone/clip.mp4", contentHash("trashed")},
		{"backups/2026-01-01/clip.mp4", contentHash("backup")},
		{"Deck_media/slide.jpg", contentHash("doc-media")},
		{"bad.jpg", "not-a-hash"},
	} {
		if err := photos.StoreContentHash(photos.StoreContentHashParams{
			Ctx: ctx, Queries: database.Queries, FS: fsys,
			RelPath: tc.path, ContentHash: tc.hash,
		}); err != nil {
			t.Fatalf("StoreContentHash(%q): %v", tc.path, err)
		}
	}

	known, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: ctx, Queries: database.Queries, Access: systemAccess(t),
		Hashes: []string{
			photoHash, videoHash,
			contentHash("notes"), contentHash("trashed"),
			contentHash("backup"), contentHash("doc-media"),
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{photoHash, videoHash}; !reflect.DeepEqual(known, want) {
		t.Fatalf("Known = %v, want %v", known, want)
	}

	// Seed a stale dhash and caption on trip/photo.jpg, then replace it.
	if err := database.Queries.UpsertPhotoHash(ctx, db.UpsertPhotoHashParams{
		RelPath:         "trip/photo.jpg",
		Dhash:           sql.NullString{String: "00000000000000ff", Valid: true},
		ContentHash:     sql.NullString{String: photoHash, Valid: true},
		EmbeddedCaption: sql.NullString{String: "old caption", Valid: true},
	}); err != nil {
		t.Fatal(err)
	}
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx: ctx, Queries: database.Queries, FS: fsys,
		RelPath: "trip/photo.jpg", ContentHash: newHash, Replaced: true,
	}); err != nil {
		t.Fatal(err)
	}
	rows := hashRows(t, database.Queries)
	if _, hasDhash := rows["trip/photo.jpg"]; hasDhash {
		t.Errorf("replaced photo kept stale dhash: %+v", rows["trip/photo.jpg"])
	}
	states, err := database.Queries.ListPhotoHashStates(ctx)
	if err != nil {
		t.Fatal(err)
	}
	for _, st := range states {
		if st.RelPath == "trip/photo.jpg" && (st.CaptionChecked || !st.HasContentHash) {
			t.Errorf("replaced photo state = %+v, want stale caption cleared and new content hash", st)
		}
	}
	found, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: ctx, Queries: database.Queries, Access: systemAccess(t),
		Hashes: []string{photoHash, newHash},
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{newHash}; !reflect.DeepEqual(found, want) {
		t.Errorf("after replace Known = %v, want %v", found, want)
	}
}

func TestKnownHashes_LeavesOutTrashedMissingAndUnreadableVideos(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	ctx := context.Background()
	database := dbtest.NewDB(t)
	svc := storageutil.NewStorageService(internalDevice{})
	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "alice", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	if err := database.Queries.SetUserPathAccess(ctx, db.SetUserPathAccessParams{
		RelPath: "shared",
		UserID:  sql.NullInt64{Int64: user.ID, Valid: true},
		Level:   accessutil.Read.String(),
	}); err != nil {
		t.Fatal(err)
	}
	member, err := accessutil.Load(accessutil.LoadParams{
		Ctx: ctx, Database: database, Storage: svc, Principal: accessutil.Principal{UserID: user.ID},
	})
	if err != nil {
		t.Fatal(err)
	}

	sharedVid := contentHash("shared-video")
	privateVid := contentHash("private-video")
	trashedVid := contentHash("trashed-video")
	goneVid := contentHash("gone-video")

	for _, tc := range []struct {
		path string
		hash string
	}{
		{"shared/clip.mp4", sharedVid},
		{"private/clip.mp4", privateVid},
		{"shared/gone.mp4", goneVid},
	} {
		if err := photos.StoreContentHash(photos.StoreContentHashParams{
			Ctx: ctx, Queries: database.Queries, RelPath: tc.path, ContentHash: tc.hash,
		}); err != nil {
			t.Fatal(err)
		}
	}
	// Simulate a stale trashed row in photo_hashes.
	seedHashes(t, database.Queries, []hashRow{
		{"", path.Join(storageutil.TrashPathPrefix, "1_clip.mp4", "clip.mp4"), "", trashedVid},
	})

	fsys := vfstest.NewMemVFS("files")
	for _, p := range []string{"shared/clip.mp4", "private/clip.mp4"} {
		if err := fsys.Write(ctx, p, bytes.NewReader([]byte("v")), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	exists := func(_, relPath string) bool {
		_, err := fsys.Stat(ctx, relPath)
		return err == nil
	}

	asked := []string{sharedVid, privateVid, trashedVid, goneVid}
	adminKnown, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: ctx, Queries: database.Queries, Access: systemAccess(t),
		Hashes: asked, Exists: exists,
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{sharedVid, privateVid}; !reflect.DeepEqual(adminKnown, want) {
		t.Errorf("admin Known = %v, want %v", adminKnown, want)
	}

	// Re-insert gone.mp4 row to confirm member access check also filters it and
	// excludes private/clip.mp4.
	if err := photos.StoreContentHash(photos.StoreContentHashParams{
		Ctx: ctx, Queries: database.Queries, RelPath: "shared/gone.mp4", ContentHash: goneVid,
	}); err != nil {
		t.Fatal(err)
	}
	memberKnown, err := photos.KnownHashes(photos.KnownHashesParams{
		Ctx: ctx, Queries: database.Queries, Access: member.Access,
		Hashes: asked, Exists: exists,
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{sharedVid}; !reflect.DeepEqual(memberKnown, want) {
		t.Errorf("member Known = %v, want %v", memberKnown, want)
	}
}
