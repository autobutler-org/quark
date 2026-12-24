package music_test

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/internal/testkit"
)

func TestOpenSubsonicFavoritesAndRatingsState(t *testing.T) {
	ctx := context.Background()
	database := dbtest.NewDB(t)
	alice := testkit.CreateUserWithAuthKey(t, database, "alice", "alice-pw")
	bob := testkit.CreateUserWithAuthKey(t, database, "bob", "bob-pw")

	albumA := "album-a-key"
	albumB := "album-b-key"

	// Validation errors.
	if err := music.SetMusicItemRating(music.SetMusicRatingParams{
		Ctx:     ctx,
		DB:      database.Db,
		UserID:  alice.ID,
		Kind:    music.MusicItemTrack,
		ItemKey: "shared/a.flac",
		Rating:  6,
	}); !errors.Is(err, music.ErrInvalidRating) {
		t.Fatalf("rating=6 err = %v, want ErrInvalidRating", err)
	}
	if err := music.StarMusicItem(music.MusicItemTargetParams{
		Ctx:     ctx,
		DB:      database.Db,
		UserID:  alice.ID,
		Kind:    music.MusicItemKind("podcast"),
		ItemKey: "x",
	}); !errors.Is(err, music.ErrInvalidItemKind) {
		t.Fatalf("invalid kind err = %v, want ErrInvalidItemKind", err)
	}
	if err := music.StarMusicItem(music.MusicItemTargetParams{
		Ctx:     ctx,
		DB:      database.Db,
		UserID:  alice.ID,
		Kind:    music.MusicItemAlbum,
		ItemKey: "   ",
	}); !errors.Is(err, music.ErrInvalidItemKey) {
		t.Fatalf("empty key err = %v, want ErrInvalidItemKey", err)
	}

	t1 := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	t2 := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)

	// Re-starring preserves the original starred timestamp (ON CONFLICT DO NOTHING).
	if err := music.StarMusicItem(music.MusicItemTargetParams{
		Ctx:       ctx,
		DB:        database.Db,
		UserID:    alice.ID,
		Kind:      music.MusicItemAlbum,
		ItemKey:   albumA,
		StarredAt: t1,
	}); err != nil {
		t.Fatalf("star albumA: %v", err)
	}
	if err := music.StarMusicItem(music.MusicItemTargetParams{
		Ctx:       ctx,
		DB:        database.Db,
		UserID:    alice.ID,
		Kind:      music.MusicItemAlbum,
		ItemKey:   albumA,
		StarredAt: t2,
	}); err != nil {
		t.Fatalf("re-star albumA: %v", err)
	}
	if err := music.StarMusicItem(music.MusicItemTargetParams{
		Ctx:       ctx,
		DB:        database.Db,
		UserID:    alice.ID,
		Kind:      music.MusicItemArtist,
		ItemKey:   "The Band",
		StarredAt: t2,
	}); err != nil {
		t.Fatalf("star artist: %v", err)
	}
	if err := music.SetMusicItemRating(music.SetMusicRatingParams{
		Ctx:     ctx,
		DB:      database.Db,
		UserID:  alice.ID,
		Kind:    music.MusicItemAlbum,
		ItemKey: albumB,
		Rating:  5,
	}); err != nil {
		t.Fatalf("rate albumB: %v", err)
	}

	aliceState, err := music.GetUserMusicState(ctx, database.Db, alice.ID)
	if err != nil {
		t.Fatalf("GetUserMusicState(alice): %v", err)
	}
	if got, ok := aliceState.AlbumStarred(albumA); !ok || !got.Equal(t1) {
		t.Fatalf("albumA starred = (%v, %v), want (%v, true)", got, ok, t1)
	}
	if _, ok := aliceState.ArtistStarred("the band"); !ok {
		t.Fatalf("expected case-insensitive artist star match")
	}
	if got := aliceState.AlbumRating(albumB); got != 5 {
		t.Fatalf("albumB rating = %d, want 5", got)
	}

	// Bob's state is completely isolated.
	bobState, err := music.GetUserMusicState(ctx, database.Db, bob.ID)
	if err != nil {
		t.Fatalf("GetUserMusicState(bob): %v", err)
	}
	if _, ok := bobState.AlbumStarred(albumA); ok || bobState.AlbumRating(albumB) != 0 {
		t.Fatalf("bob saw alice's state: %+v", bobState)
	}

	// Clear rating and unstar.
	if err := music.SetMusicItemRating(music.SetMusicRatingParams{
		Ctx:     ctx,
		DB:      database.Db,
		UserID:  alice.ID,
		Kind:    music.MusicItemAlbum,
		ItemKey: albumB,
		Rating:  0,
	}); err != nil {
		t.Fatalf("clear rating: %v", err)
	}
	if err := music.UnstarMusicItem(music.MusicItemTargetParams{
		Ctx:     ctx,
		DB:      database.Db,
		UserID:  alice.ID,
		Kind:    music.MusicItemAlbum,
		ItemKey: albumA,
	}); err != nil {
		t.Fatalf("unstar albumA: %v", err)
	}
	aliceState, err = music.GetUserMusicState(ctx, database.Db, alice.ID)
	if err != nil {
		t.Fatalf("GetUserMusicState(alice after clear): %v", err)
	}
	if _, ok := aliceState.AlbumStarred(albumA); ok || aliceState.AlbumRating(albumB) != 0 {
		t.Fatalf("expected cleared state, got %+v", aliceState)
	}
}
