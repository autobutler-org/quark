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

func TestOpenSubsonicCatalogHelpers(t *testing.T) {
	database := library(t)
	ctx := context.Background()
	admin := adminAccess(t)
	member := memberAccess(t, database, "shared")

	// ListCatalogTracks exposes stable IDs and enforces per-account visibility.
	adminTracks, err := music.ListCatalogTracks(ctx, database.Db, admin)
	if err != nil {
		t.Fatalf("admin ListCatalogTracks: %v", err)
	}
	if len(adminTracks) != 5 {
		t.Fatalf("admin tracks = %d, want 5", len(adminTracks))
	}
	memberTracks, err := music.ListCatalogTracks(ctx, database.Db, member)
	if err != nil {
		t.Fatalf("member ListCatalogTracks: %v", err)
	}
	if len(memberTracks) != 3 {
		t.Fatalf("member tracks = %d, want 3", len(memberTracks))
	}

	// GetTrackByID hides unreadable tracks identically to missing tracks.
	var privateTrack music.CatalogTrack
	for _, tr := range adminTracks {
		if tr.Title == "Epsilon" {
			privateTrack = tr
			break
		}
	}
	if privateTrack.ID <= 0 {
		t.Fatalf("expected positive ID for Epsilon track, got %+v", privateTrack)
	}
	if _, found, err := music.GetTrackByID(ctx, database.Db, admin, privateTrack.ID); err != nil || !found {
		t.Fatalf("admin GetTrackByID: found=%v err=%v", found, err)
	}
	if _, found, err := music.GetTrackByID(ctx, database.Db, member, privateTrack.ID); err != nil || found {
		t.Fatalf("member GetTrackByID on private track: found=%v err=%v, want false", found, err)
	}

	// GetAlbumByKey returns only readable tracks of a partially-readable album.
	album, tracks, found, err := music.GetAlbumByKey(ctx, database.Db, member, memberTracks[0].AlbumKey)
	if err != nil || !found {
		t.Fatalf("member GetAlbumByKey: found=%v err=%v", found, err)
	}
	if album.Title != "Mixed" || len(tracks) != 2 {
		t.Fatalf("member Mixed album = %+v (%d tracks), want 2 readable tracks", album, len(tracks))
	}
	if _, _, found, err := music.GetAlbumByKey(ctx, database.Db, member, privateTrack.AlbumKey); err != nil || found {
		t.Fatalf("member GetAlbumByKey on private album: found=%v err=%v, want false", found, err)
	}

	// ListCatalogGenres counts distinct albums and songs per caller.
	genres, err := music.ListCatalogGenres(ctx, database.Db, member)
	if err != nil {
		t.Fatalf("member ListCatalogGenres: %v", err)
	}
	if len(genres) != 2 || genres[0].Name != "Jazz" || genres[1].Name != "Rock" || genres[1].SongCount != 2 || genres[1].AlbumCount != 1 {
		t.Fatalf("member genres = %+v", genres)
	}

	// ListAlbumList sorts: alphabeticalByName, byYear, byGenre, recent, frequent.
	byName, err := music.ListAlbumList(music.ListAlbumListParams{
		Ctx: ctx, DB: database.Db, Access: member, Type: music.AlbumListAlphabeticalByName, Limit: 10,
	})
	if err != nil || len(byName) != 2 || byName[0].Title != "Mixed" || byName[1].Title != "Solo" {
		t.Fatalf("byName = %+v, err=%v", byName, err)
	}
	byYear, err := music.ListAlbumList(music.ListAlbumListParams{
		Ctx: ctx, DB: database.Db, Access: member, Type: music.AlbumListByYear, FromYear: 1985, ToYear: 1995, Limit: 10,
	})
	if err != nil || len(byYear) != 1 || byYear[0].Title != "Solo" {
		t.Fatalf("byYear = %+v, err=%v", byYear, err)
	}
	byGenre, err := music.ListAlbumList(music.ListAlbumListParams{
		Ctx: ctx, DB: database.Db, Access: member, Type: music.AlbumListByGenre, Genre: "jazz", Limit: 10,
	})
	if err != nil || len(byGenre) != 1 || byGenre[0].Title != "Solo" {
		t.Fatalf("byGenre = %+v, err=%v", byGenre, err)
	}

	// Record plays for member to test recent and frequent album lists.
	now := time.Now().UTC().Truncate(time.Second)
	for range 2 {
		if err := music.RecordPlay(music.RecordPlayParams{
			Ctx: ctx, DB: database.Db, UserID: member.Principal().UserID,
			Serial: memberTracks[0].Serial, RelPath: memberTracks[0].RelPath, PlayedAt: now.Add(-time.Minute),
		}); err != nil {
			t.Fatalf("RecordPlay mixed: %v", err)
		}
	}
	if err := music.RecordPlay(music.RecordPlayParams{
		Ctx: ctx, DB: database.Db, UserID: member.Principal().UserID,
		Serial: memberTracks[2].Serial, RelPath: memberTracks[2].RelPath, PlayedAt: now,
	}); err != nil {
		t.Fatalf("RecordPlay solo: %v", err)
	}
	recent, err := music.ListAlbumList(music.ListAlbumListParams{
		Ctx: ctx, DB: database.Db, Access: member, Type: music.AlbumListRecent, Limit: 10,
	})
	if err != nil || len(recent) != 2 || recent[0].Title != "Solo" || recent[1].Title != "Mixed" {
		t.Fatalf("recent = %+v, err=%v", recent, err)
	}
	frequent, err := music.ListAlbumList(music.ListAlbumListParams{
		Ctx: ctx, DB: database.Db, Access: member, Type: music.AlbumListFrequent, Limit: 10,
	})
	if err != nil || len(frequent) != 2 || frequent[0].Title != "Mixed" || frequent[1].Title != "Solo" {
		t.Fatalf("frequent = %+v, err=%v", frequent, err)
	}

	// SearchCatalog supports both empty full-sync queries and filtered queries.
	fullSync, err := music.SearchCatalog(music.SearchCatalogParams{
		Ctx: ctx, DB: database.Db, Access: member, Query: `""`,
		ArtistCount: 20, AlbumCount: 20, SongCount: 20,
	})
	if err != nil {
		t.Fatalf("SearchCatalog empty: %v", err)
	}
	if len(fullSync.Artists) != 2 || len(fullSync.Albums) != 2 || len(fullSync.Songs) != 3 {
		t.Fatalf("fullSync = %d artists, %d albums, %d songs", len(fullSync.Artists), len(fullSync.Albums), len(fullSync.Songs))
	}
	secretSearch, err := music.SearchCatalog(music.SearchCatalogParams{
		Ctx: ctx, DB: database.Db, Access: member, Query: "Secret",
		ArtistCount: 20, AlbumCount: 20, SongCount: 20,
	})
	if err != nil {
		t.Fatalf("SearchCatalog Secret: %v", err)
	}
	if len(secretSearch.Artists) != 0 || len(secretSearch.Albums) != 0 || len(secretSearch.Songs) != 0 {
		t.Fatalf("member saw private Secret in search: %+v", secretSearch)
	}
}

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
