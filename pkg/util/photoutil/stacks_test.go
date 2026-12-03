package photoutil_test

import (
	"context"
	"database/sql"
	"fmt"
	"strconv"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
)

// stackHash is a dHash with detail in it: half its bits set.
const stackHash = "a5c3f00f5a3c0ff0"

// flipped is stackHash with its lowest n bits flipped: a frame that differs
// from it by n bits.
func flipped(n int) string {
	h, _ := strconv.ParseUint(stackHash, 16, 64)
	return fmt.Sprintf("%016x", h^(1<<n-1))
}

var stackStart = time.Date(2026, 6, 1, 12, 0, 0, 0, time.UTC)

func member(relPath string, at time.Duration, dhash string) photoutil.StackMember {
	return photoutil.StackMember{
		Photo:   photoutil.DuplicatePhoto{RelPath: relPath},
		TakenAt: stackStart.Add(at),
		DHash:   dhash,
	}
}

// TestGroupStacks_RawJPEGPair: a RAW and a JPEG with the same name in the
// same folder are one stack, metadata or none, showing the JPEG.
func TestGroupStacks_RawJPEGPair(t *testing.T) {
	stacks := photoutil.GroupStacks(photoutil.GroupStacksParams{Members: []photoutil.StackMember{
		{Photo: photoutil.DuplicatePhoto{RelPath: "trip/A.NEF"}},
		{Photo: photoutil.DuplicatePhoto{RelPath: "trip/A.JPG"}},
		{Photo: photoutil.DuplicatePhoto{RelPath: "trip/B.JPG"}},
		{Photo: photoutil.DuplicatePhoto{RelPath: "other/A.NEF"}},
	}}).Stacks
	if len(stacks) != 2 {
		t.Fatalf("stacked %v, want only trip/A.NEF and trip/A.JPG", stacks)
	}
	jpeg := stacks[photoutil.DuplicatePhoto{RelPath: "trip/A.JPG"}]
	raw := stacks[photoutil.DuplicatePhoto{RelPath: "trip/A.NEF"}]
	if jpeg.ID == "" || jpeg.ID != raw.ID {
		t.Errorf("ids %q and %q, want one stack", jpeg.ID, raw.ID)
	}
	if jpeg.Kind != photoutil.StackKindRaw {
		t.Errorf("kind = %q, want %q", jpeg.Kind, photoutil.StackKindRaw)
	}
	if jpeg.Rank != 0 || raw.Rank != 1 {
		t.Errorf("ranks JPEG %d, RAW %d; want the JPEG as the pick", jpeg.Rank, raw.Rank)
	}
}

// TestGroupStacks_Burst: fifteen frames over three seconds, each a bit or two
// off the last, are one burst, its first frame the pick.
func TestGroupStacks_Burst(t *testing.T) {
	var members []photoutil.StackMember
	for i := range 15 {
		members = append(members, member(fmt.Sprintf("burst/IMG_%02d.JPG", i), time.Duration(i)*200*time.Millisecond, flipped(i%3)))
	}
	stacks := photoutil.GroupStacks(photoutil.GroupStacksParams{Members: members}).Stacks
	if len(stacks) != 15 {
		t.Fatalf("stacked %d frames, want 15", len(stacks))
	}
	first := stacks[members[0].Photo]
	for _, m := range members {
		got := stacks[m.Photo]
		if got.ID != first.ID || got.Kind != photoutil.StackKindBurst {
			t.Errorf("%s in %+v, want burst %q", m.Photo.RelPath, got, first.ID)
		}
	}
	if first.Rank != 0 {
		t.Errorf("first frame's rank = %d, want 0", first.Rank)
	}
}

// TestGroupStacks_DifferentPhotosStayApart: two photos taken a second apart
// that look nothing alike are two photos, and so are two alike that were
// taken minutes apart.
func TestGroupStacks_DifferentPhotosStayApart(t *testing.T) {
	stacks := photoutil.GroupStacks(photoutil.GroupStacksParams{Members: []photoutil.StackMember{
		member("a/one.jpg", 0, stackHash),
		member("a/two.jpg", time.Second, "5a3c0ff0a5c3f00f"),
		member("a/three.jpg", 5*time.Minute, stackHash),
		// Alike and a second apart, but in another folder.
		member("b/four.jpg", time.Second, stackHash),
	}}).Stacks
	if len(stacks) != 0 {
		t.Errorf("stacked %v, want nothing", stacks)
	}
}

// TestListPhotos_Stacks: with Stacks the listing marks a pair and a burst
// and moves each one's members together, pick first, while total still
// counts every photo. Without it nothing is marked.
func TestListPhotos_Stacks(t *testing.T) {
	files := map[string]string{
		"A.NEF": "raw", "A.JPG": "jpeg",
		"b1.jpg": "x", "b2.jpg": "x", "b3.jpg": "x",
		"m.jpg": "x", "z.jpg": "x",
	}
	database := dbtest.NewDB(t)
	for name, at := range map[string]time.Duration{"b1.jpg": 0, "b2.jpg": time.Second, "b3.jpg": 2 * time.Second} {
		if err := database.Queries.UpsertPhotoHash(context.Background(), db.UpsertPhotoHashParams{
			RelPath: name, Dhash: sql.NullString{String: stackHash, Valid: true},
			TakenAt: sql.NullTime{Time: stackStart.Add(at), Valid: true}, TakenChecked: true,
		}); err != nil {
			t.Fatal(err)
		}
	}
	list := func(stacks bool) photoutil.ListPhotosResult {
		page, err := photoutil.ListPhotos(photoutil.ListPhotosParams{
			Ctx: context.Background(), Registry: twoDevices(t, files, nil), Access: systemAccess(t),
			// Descending by name puts z, m and the burst's b3 ahead of b1.
			Sort: photoutil.SortName, Order: photoutil.OrderDesc, Limit: 50,
			Queries: database.Queries, Stacks: stacks,
		})
		if err != nil {
			t.Fatal(err)
		}
		return page
	}

	page := list(true)
	var got []string
	for _, p := range page.Photos {
		got = append(got, p.RelPath+"/"+p.StackKind)
	}
	want := []string{"z.jpg/", "m.jpg/", "b1.jpg/burst", "b2.jpg/burst", "b3.jpg/burst", "A.JPG/raw", "A.NEF/raw"}
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Errorf("listed %v, want %v", got, want)
	}
	if page.Total != 7 {
		t.Errorf("total = %d, want 7", page.Total)
	}
	for _, p := range list(false).Photos {
		if p.StackID != "" {
			t.Errorf("%s marked %q without Stacks", p.RelPath, p.StackID)
		}
	}
}
