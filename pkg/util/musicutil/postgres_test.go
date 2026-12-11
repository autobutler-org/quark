package musicutil_test

import (
	"context"
	"database/sql"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/musicutil"
)

// TestMusicOnPostgres runs the scan, every browse query, and full-text search
// on PostgreSQL and checks they agree with SQLite.
func TestMusicOnPostgres(t *testing.T) {
	database, err := db.ConnectToPostgres(dbtest.PostgresURL(t))
	if err != nil {
		t.Fatalf("ConnectToPostgres: %v", err)
	}
	t.Cleanup(func() { _ = database.Db.Close() })
	sqlite := library(t)
	ctx := context.Background()
	seed(t, database.Db, append(slices.Clone(libraryTracks), mixedCaseTracks...)...)
	seed(t, sqlite.Db, mixedCaseTracks...)
	admin := adminAccess(t)

	for _, sort := range []musicutil.TrackSort{musicutil.SortAlbumOrder, musicutil.SortTitle, musicutil.SortYear, musicutil.SortAdded} {
		for _, desc := range []bool{false, true} {
			params := musicutil.ListTracksParams{Ctx: ctx, Access: admin, Sort: sort, Descending: desc}
			params.DB = sqlite.Db
			want, err := musicutil.ListTracks(params)
			if err != nil {
				t.Fatal(err)
			}
			params.DB = database.Db
			got, err := musicutil.ListTracks(params)
			if err != nil {
				t.Fatalf("ListTracks sort %q on PostgreSQL: %v", sort, err)
			}
			if !reflect.DeepEqual(titles(got.Tracks), titles(want.Tracks)) || got.Total != want.Total {
				t.Errorf("sort %q desc %v: PostgreSQL %v, SQLite %v", sort, desc, titles(got.Tracks), titles(want.Tracks))
			}
		}
	}
	// Displayed names are compared too: a group's spelling must not follow
	// the engine's collation (#3306).
	for name, list := range map[string]func(*sql.DB) (any, error){
		"albums": func(conn *sql.DB) (any, error) {
			return musicutil.ListAlbums(musicutil.ListAlbumsParams{Ctx: ctx, DB: conn, Access: admin})
		},
		"artists": func(conn *sql.DB) (any, error) {
			return musicutil.ListArtists(musicutil.ListArtistsParams{Ctx: ctx, DB: conn, Access: admin})
		},
		"genres": func(conn *sql.DB) (any, error) {
			return musicutil.ListGenres(musicutil.ListGenresParams{Ctx: ctx, DB: conn, Access: admin})
		},
	} {
		want, err := list(sqlite.Db)
		if err != nil {
			t.Fatal(err)
		}
		got, err := list(database.Db)
		if err != nil {
			t.Errorf("%s on PostgreSQL: %v", name, err)
			continue
		}
		if !reflect.DeepEqual(got, want) {
			t.Errorf("%s: PostgreSQL %+v\nSQLite     %+v", name, got, want)
		}
	}
	// Full-text music search runs natively on PostgreSQL (066_music_search)
	// and matches SQLite across tags, access grants, column filters and
	// accent folding.
	seed(t, database.Db, track{path: "shared/cafe/1.flac", title: "Café Song", artist: "Dee", album: "Cafés", genre: "Pop"})
	shared := memberAccess(t, database, "shared")
	search := func(query string, member bool) []string {
		t.Helper()
		access := admin
		if member {
			access = shared
		}
		got, err := musicutil.Search(musicutil.SearchParams{Ctx: ctx, DB: database.Db, Access: access, Query: query})
		if err != nil {
			t.Fatalf("Search(%q) on PostgreSQL: %v", query, err)
		}
		out := []string{}
		for _, r := range got.Results {
			out = append(out, r.Track.Title)
			if !strings.Contains(r.Snippet, "<b>") {
				t.Errorf("PostgreSQL snippet %q has no highlighted match", r.Snippet)
			}
		}
		return out
	}

	if got := search("ann", false); len(got) != 6 {
		t.Errorf("PostgreSQL admin search ann = %v, want the six Ann tracks from libraryTracks and mixedCaseTracks", got)
	}
	if got := search("ann", true); len(got) != 2 {
		t.Errorf("PostgreSQL member search ann = %v, want only the two shared Ann tracks", got)
	}
	if got := search("secret", true); len(got) != 0 {
		t.Errorf("PostgreSQL member search secret = %v, want nothing from the private folder", got)
	}
	if got := search("genre:jazz", false); len(got) != 1 || got[0] != "Gamma" {
		t.Errorf("PostgreSQL search genre:jazz = %v, want [Gamma]", got)
	}
	if got := search("cafe", true); len(got) != 1 || got[0] != "Café Song" {
		t.Errorf("PostgreSQL search cafe = %v, want the accented track", got)
	}
	if got := search(`odd "quote`, false); len(got) != 0 {
		t.Errorf("PostgreSQL search with a stray quote = %v, want no matches and no error", got)
	}

	if _, err := musicutil.MovePath(musicutil.MovePathParams{Ctx: ctx, DB: database.Db, Serial: usbSerial, OldPath: "shared", NewPath: "moved"}); err != nil {
		t.Errorf("MovePath: %v", err)
	}
	if got := search("cafe", false); len(got) != 1 || got[0] != "Café Song" {
		t.Errorf("PostgreSQL search cafe after MovePath = %v, want [Café Song]", got)
	}
}
