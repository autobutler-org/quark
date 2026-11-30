package photoutil_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"errors"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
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

	result, err := photoutil.KnownHashes(photoutil.KnownHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t),
		Hashes: []string{hike, missing, beach, hike},
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{hike, beach}; !reflect.DeepEqual(result.Known, want) {
		t.Errorf("Known = %v, want %v", result.Known, want)
	}
}

func TestKnownHashes_NoHashesIsAnEmptyList(t *testing.T) {
	database := dbtest.NewDB(t)
	result, err := photoutil.KnownHashes(photoutil.KnownHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t),
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.Known == nil || len(result.Known) != 0 {
		t.Errorf("Known = %#v, want an empty, non-nil list", result.Known)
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
			result, err := photoutil.KnownHashes(photoutil.KnownHashesParams{
				Ctx: ctx, Queries: database.Queries, Access: tc.access, Hashes: asked,
			})
			if err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(result.Known, tc.want) {
				t.Errorf("Known = %v, want %v", result.Known, tc.want)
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

	result, err := photoutil.KnownHashes(photoutil.KnownHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t),
		Hashes: []string{kept, trashed, gone},
		Exists: func(_, relPath string) bool { return relPath != "gone.jpg" },
	})
	if err != nil {
		t.Fatal(err)
	}
	if want := []string{kept}; !reflect.DeepEqual(result.Known, want) {
		t.Errorf("Known = %v, want %v", result.Known, want)
	}
}

func TestKnownHashes_RejectsTooManyOrMalformedHashes(t *testing.T) {
	database := dbtest.NewDB(t)
	valid := contentHash("photo")
	tooMany := make([]string, photoutil.MaxKnownHashes+1)
	for i := range tooMany {
		tooMany[i] = valid
	}
	atTheLimit := tooMany[:photoutil.MaxKnownHashes]

	for name, hashes := range map[string][]string{
		"too many":      tooMany,
		"uppercase hex": {strings.ToUpper(valid)},
		"too short":     {valid[:63]},
		"too long":      {valid + "0"},
		"not hex":       {strings.Repeat("z", 64)},
		"empty":         {valid, ""},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := photoutil.KnownHashes(photoutil.KnownHashesParams{
				Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t), Hashes: hashes,
			})
			if !errors.Is(err, photoutil.ErrInvalidHashes) {
				t.Errorf("err = %v, want ErrInvalidHashes", err)
			}
		})
	}

	if _, err := photoutil.KnownHashes(photoutil.KnownHashesParams{
		Ctx: context.Background(), Queries: database.Queries, Access: systemAccess(t), Hashes: atTheLimit,
	}); err != nil {
		t.Errorf("%d hashes: %v, want no error", len(atTheLimit), err)
	}
}
