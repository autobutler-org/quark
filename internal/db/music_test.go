package db_test

import (
	"context"
	"database/sql"
	"errors"
	"reflect"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

func TestMusicLibrarySchema(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	conn := database.Db

	for _, index := range []string{
		"idx_music_tracks_album",
		"idx_music_tracks_artist",
		"idx_music_tracks_genre",
		"idx_music_tracks_search_vector",
	} {
		var n int
		if err := conn.QueryRow(
			`SELECT COUNT(*) FROM pg_indexes WHERE schemaname = current_schema() AND indexname = $1`, index,
		).Scan(&n); err != nil {
			t.Fatal(err)
		}
		if n != 1 {
			t.Errorf("index %s missing", index)
		}
	}

	if _, err := conn.ExecContext(ctx, `INSERT INTO music_tracks (serial, rel_path, size, mtime, scanner_version) VALUES ('', 'bare.mp3', 1, 2, 3)`); err != nil {
		t.Fatal(err)
	}
	var title, cover string
	var exact int64
	var trackNo sql.NullInt64
	if err := conn.QueryRowContext(ctx, `SELECT title, duration_exact, track_no, cover_source FROM music_tracks WHERE rel_path = 'bare.mp3'`).Scan(&title, &exact, &trackNo, &cover); err != nil {
		t.Fatal(err)
	}
	if title != "" || cover != "" || exact != 1 || trackNo.Valid {
		t.Fatalf("defaults: title %q cover %q exact %d track %v", title, cover, exact, trackNo)
	}
	if _, err := conn.ExecContext(ctx, `INSERT INTO music_tracks (serial, rel_path, size, mtime, scanner_version) VALUES ('', 'bare.mp3', 1, 2, 3)`); err == nil {
		t.Fatal("a second row for the same file was accepted")
	}
}

func TestMusicTrackSearchFollowsWrites(t *testing.T) {
	database := dbtest.NewDB(t)
	ctx := context.Background()
	q := database.Queries

	put := func(rel, title, artist string) {
		t.Helper()
		_, err := q.UpsertMusicTrack(ctx, db.UpsertMusicTrackParams{
			Serial: "", RelPath: rel, Size: 1, Mtime: 1, ScannerVersion: 1,
			Title: title, Artist: artist, AlbumArtist: artist, Album: "Blue", AlbumKey: "key",
			DurationExact: 1,
		})
		if err != nil {
			t.Fatal(err)
		}
	}
	match := func(query string) []string {
		t.Helper()
		hits, err := db.SearchMusicTracks(ctx, database.Db, db.SearchMusicParams{Query: query, Limit: 20})
		if err != nil {
			t.Fatal(err)
		}
		got := make([]string, 0, len(hits))
		for _, h := range hits {
			got = append(got, h.Track.RelPath)
		}
		return got
	}

	put("music/a.flac", "Café", "Nina")
	if got, want := match("cafe"), []string{"music/a.flac"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("search cafe = %v, want %v", got, want)
	}
	if got, want := match("artist : nina"), []string{"music/a.flac"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("search artist = %v, want %v", got, want)
	}
	if got := match("artist : sam"); len(got) != 0 {
		t.Fatalf("search sam = %v, want none", got)
	}

	put("music/a.flac", "Café", "Sam")
	if got := match("nina"); len(got) != 0 {
		t.Fatalf("after the artist change search nina = %v", got)
	}
	if got, want := match("sam"), []string{"music/a.flac"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("after the artist change search sam = %v, want %v", got, want)
	}

	if err := q.MoveMusicTracks(ctx, db.MoveMusicTracksParams{OldRelPath: "music/a.flac", NewRelPath: "moved/a.flac"}); err != nil {
		t.Fatal(err)
	}
	if got, want := match("cafe"), []string{"moved/a.flac"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("after the move search cafe = %v, want %v", got, want)
	}

	if err := q.DeleteMusicTracksUnder(ctx, db.DeleteMusicTracksUnderParams{RelPath: "moved/a.flac"}); err != nil {
		t.Fatal(err)
	}
	if got := match("cafe"); len(got) != 0 {
		t.Fatalf("after the delete search cafe = %v", got)
	}
	if _, err := q.GetMusicTrackScanState(ctx, db.GetMusicTrackScanStateParams{RelPath: "moved/a.flac"}); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("deleted track still has a scan state: %v", err)
	}
}
