package playback_test

// cspell:ignore bluray heist tmdb

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/playback"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
)

func TestLibraryKindOf(t *testing.T) {
	for _, tc := range []struct {
		name string
		kind playback.LibraryKind
		ok   bool
	}{
		{"Movies", playback.LibraryMovies, true},
		{"films", playback.LibraryMovies, true},
		{"TV", playback.LibraryTV, true},
		{"TV Shows", playback.LibraryTV, true},
		{"tv_shows", playback.LibraryTV, true},
		{"TV-Series", playback.LibraryTV, true},
		{"Television", playback.LibraryTV, true},
		{"Movies 2", "", false},
		{"Home Videos", "", false},
	} {
		kind, ok := playback.LibraryKindOf(tc.name)
		if kind != tc.kind || ok != tc.ok {
			t.Errorf("LibraryKindOf(%q) = %q, %v; want %q, %v", tc.name, kind, ok, tc.kind, tc.ok)
		}
	}
}

func TestParseTitle(t *testing.T) {
	for _, tc := range []struct {
		name  string
		title string
		year  int
	}{
		{"Movie (2019)", "Movie", 2019},
		{"Heist.2019.1080p.BluRay.x264", "Heist", 2019},
		{"The.Matrix.1999", "The Matrix", 1999},
		{"1917 (2019)", "1917", 2019},
		{"1917", "1917", 0},
		{"2001 A Space Odyssey (1968)", "2001 A Space Odyssey", 1968},
		{"Blade Runner 2049 (2017)", "Blade Runner 2049", 2017},
		{"Heist [2019]", "Heist", 0},
		{"Heist 1080p", "Heist", 0},
		{"Mr. Nobody", "Mr. Nobody", 0},
		{"Some_Home_Movie", "Some Home Movie", 0},
		{"Heist (2019) {tmdb-123}", "Heist", 2019},
	} {
		title, year := playback.ParseTitle(tc.name)
		if title != tc.title || year != tc.year {
			t.Errorf("ParseTitle(%q) = %q, %d; want %q, %d", tc.name, title, year, tc.title, tc.year)
		}
	}
}

func TestParseEpisode(t *testing.T) {
	for _, tc := range []struct {
		stem    string
		leading bool
		want    playback.EpisodeRef
	}{
		{"Show S01E03", false, playback.EpisodeRef{Show: "Show", Season: 1, Episode: 3}},
		{"Show S01E03 Pilot", false, playback.EpisodeRef{Show: "Show", Season: 1, Episode: 3, Title: "Pilot"}},
		{"Show.Name.s02e10.The.End.720p.WEB-DL", false, playback.EpisodeRef{Show: "Show Name", Season: 2, Episode: 10, Title: "The End"}},
		{"Show - S01E01E02 - Double", false, playback.EpisodeRef{Show: "Show", Season: 1, Episode: 1, Title: "Double"}},
		{"Show 1x03", false, playback.EpisodeRef{Show: "Show", Season: 1, Episode: 3}},
		{"Show.1x03.Title", false, playback.EpisodeRef{Show: "Show", Season: 1, Episode: 3, Title: "Title"}},
		{"03 - Title", true, playback.EpisodeRef{Season: -1, Episode: 3, Title: "Title"}},
		{"03", true, playback.EpisodeRef{Season: -1, Episode: 3}},
		{"Show - Episode 7", false, playback.EpisodeRef{Show: "Show", Season: -1, Episode: 7}},
		{"Show (2005) S03E04", false, playback.EpisodeRef{Show: "Show", Season: 3, Episode: 4}},
		{"Behind the curtain", false, playback.EpisodeRef{Season: -1, Title: "Behind the curtain"}},
		{"1920x1080 clip", false, playback.EpisodeRef{Season: -1, Title: "1920x1080 clip"}},
	} {
		if got := playback.ParseEpisode(tc.stem, tc.leading); got != tc.want {
			t.Errorf("ParseEpisode(%q, %v) = %+v; want %+v", tc.stem, tc.leading, got, tc.want)
		}
	}
}

func TestParseSeasonFolder(t *testing.T) {
	for _, tc := range []struct {
		name   string
		season int
		ok     bool
	}{
		{"Season 1", 1, true},
		{"season 02", 2, true},
		{"S03", 3, true},
		{"Series 4", 4, true},
		{"Specials", 0, true},
		{"Extras", 0, false},
		{"Show", 0, false},
	} {
		season, ok := playback.ParseSeasonFolder(tc.name)
		if season != tc.season || ok != tc.ok {
			t.Errorf("ParseSeasonFolder(%q) = %d, %v; want %d, %v", tc.name, season, ok, tc.season, tc.ok)
		}
	}
}

// newTheaterHarness serves the playback routes over a drive holding a Movies
// and a TV library, a private library bob cannot read, and a folder that is
// not a library at all.
func newTheaterHarness(t *testing.T) playbackHarness {
	t.Helper()
	store := testkit.NewSystemStorage(t)
	ctx := context.Background()
	database := dbtest.NewDB(t)
	founder := testkit.CreateUser(t, database, "founder")
	user := testkit.CreateUser(t, database, "bob")
	testkit.GrantPathAccess(t, database, user.ID, "Media", accessutil.Read)
	testkit.GrantPathAccess(t, database, user.ID, "users/bob", accessutil.Read)
	for _, rel := range []string{
		"Media/Movies/Heist (2019)/heist-1080p.mkv",
		"Media/Movies/Heist (2019)/poster.jpg",
		"Media/Movies/Heist (2019)/Extras/Trailer.mp4",
		"Media/Movies/Heist (2019)/sample.mkv",
		"Media/Movies/The.Matrix.1999.1080p.BluRay.mkv",
		"Media/Movies/poster.jpg",
		"Media/Movies/Arrival (2016).mp4",
		"Media/Movies/notes.txt",
		"Media/TV Shows/Show/folder.jpg",
		"Media/TV Shows/Show/Season 2/01 - Return.mkv",
		"Media/TV Shows/Show/Season 1/Show S01E10.mkv",
		"Media/TV Shows/Show/Season 1/Show S01E02.mkv",
		"Media/TV Shows/Show/Season 1/poster.jpg",
		"Media/TV Shows/Show/Specials/Show S00E01.mkv",
		"Media/TV Shows/Other.Show.1x03.mkv",
		"Private/Movies/Secret (2020).mp4",
		"users/bob/Films/Home (2021).mp4",
		"users/bob/Clips/Movies/Too Deep (2022).mp4",
		"Clips/Movie (2001).mp4",
	} {
		if err := store.Files.Write(ctx, rel, strings.NewReader("x"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	h := playbackHarness{
		queries:   database.Queries,
		principal: &accessutil.Principal{},
		founder:   accessutil.Principal{UserID: founder.ID, IsAdmin: true},
		user:      accessutil.Principal{UserID: user.ID},
	}
	*h.principal = h.user
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return *h.principal }),
		testkit.WithRouter(playback.NewRouter(playback.Deps{
			Database:    database,
			Storage:     store.Service,
			VFSRegistry: store.Registry,
		})),
	)
	return h
}

func (h playbackHarness) theater(t *testing.T) playback.Theater {
	t.Helper()
	w := h.do(http.MethodGet, "/api/v1/playback/theater", "")
	var theater playback.Theater
	if err := json.Unmarshal(w.Body.Bytes(), &theater); w.Code != http.StatusOK || err != nil {
		t.Fatalf("GET /playback/theater = %d %s: %v", w.Code, w.Body.String(), err)
	}
	return theater
}

func TestTheater_GroupsMoviesAndShows(t *testing.T) {
	h := newTheaterHarness(t)
	theater := h.theater(t)

	var libraries []string
	for _, library := range theater.Libraries {
		libraries = append(libraries, string(library.Kind)+":"+library.RelPath)
	}
	if got, want := strings.Join(libraries, " "), "movies:Media/Movies tv:Media/TV Shows movies:users/bob/Films"; got != want {
		t.Errorf("libraries = %s, want %s", got, want)
	}

	var movies []string
	for _, movie := range theater.Movies {
		movies = append(movies, movie.Title+"|"+movie.RelPath+"|"+movie.PosterRelPath)
	}
	wantMovies := []string{
		"Arrival|Media/Movies/Arrival (2016).mp4|",
		"Heist|Media/Movies/Heist (2019)/heist-1080p.mkv|Media/Movies/Heist (2019)/poster.jpg",
		"Home|users/bob/Films/Home (2021).mp4|",
		"The Matrix|Media/Movies/The.Matrix.1999.1080p.BluRay.mkv|",
	}
	if strings.Join(movies, "\n") != strings.Join(wantMovies, "\n") {
		t.Errorf("movies =\n%s\nwant\n%s", strings.Join(movies, "\n"), strings.Join(wantMovies, "\n"))
	}

	var shows []string
	for _, show := range theater.Shows {
		line := show.Title + " [" + show.PosterRelPath + "]"
		for _, season := range show.Seasons {
			for _, episode := range season.Episodes {
				line += " " + season.PosterRelPath + ":" + episode.Name
			}
		}
		shows = append(shows, line)
	}
	wantShows := []string{
		"Other Show [] :Other.Show.1x03.mkv",
		"Show [Media/TV Shows/Show/folder.jpg]" +
			" Media/TV Shows/Show/Season 1/poster.jpg:Show S01E02.mkv" +
			" Media/TV Shows/Show/Season 1/poster.jpg:Show S01E10.mkv" +
			" Media/TV Shows/Show/folder.jpg:01 - Return.mkv" +
			" Media/TV Shows/Show/folder.jpg:Show S00E01.mkv",
	}
	if strings.Join(shows, "\n") != strings.Join(wantShows, "\n") {
		t.Errorf("shows =\n%s\nwant\n%s", strings.Join(shows, "\n"), strings.Join(wantShows, "\n"))
	}
	show := theater.Shows[1]
	if len(show.Seasons) != 3 || show.Seasons[0].Number != 1 || show.Seasons[1].Number != 2 || show.Seasons[2].Number != 0 {
		t.Errorf("seasons = %+v, want 1, 2, then Specials", show.Seasons)
	}
	if ep := show.Seasons[1].Episodes[0]; ep.Number != 1 || ep.Title != "Return" {
		t.Errorf("season 2 episode = %+v, want 1 Return", ep)
	}
}

func TestTheater_CarriesTheCallersPlaybackState(t *testing.T) {
	h := newTheaterHarness(t)
	h.state(t, http.MethodPut, "/api/v1/playback", `{"relPath":"Media/Movies/Arrival (2016).mp4","positionMs":30000,"durationMs":100000}`)
	h.state(t, http.MethodPut, "/api/v1/playback/watched", `{"relPath":"Media/TV Shows/Show/Season 1/Show S01E02.mkv","watched":true}`)

	theater := h.theater(t)
	if got := theater.Movies[0].State; got.PositionMs != 30000 || got.Watched {
		t.Errorf("Arrival state = %+v, want in progress at 30000", got)
	}
	if got := theater.Shows[1].Seasons[0].Episodes[0].State; !got.Watched {
		t.Errorf("S01E02 state = %+v, want watched", got)
	}
	if got := theater.Movies[1].State; got != (playback.State{}) {
		t.Errorf("Heist state = %+v, want the zero state", got)
	}

	*h.principal = h.founder
	if got := h.theater(t).Movies[0].State; got != (playback.State{}) {
		t.Errorf("another account's Arrival state = %+v, want the zero state", got)
	}
}

func TestTheater_FounderSeesEveryReadableLibrary(t *testing.T) {
	h := newTheaterHarness(t)
	*h.principal = h.founder
	theater := h.theater(t)
	if len(theater.Libraries) != 4 {
		t.Fatalf("libraries = %+v, want Media/Movies, Media/TV Shows, Private/Movies and users/bob/Films", theater.Libraries)
	}
	if len(theater.Movies) != 5 {
		t.Errorf("movies = %+v, want the private film too", theater.Movies)
	}
}

type stubPlaybackQuerier struct {
	db.Querier
}

func (stubPlaybackQuerier) ListPlaybackStates(context.Context, int64) ([]db.PlaybackState, error) {
	return nil, nil
}

func TestFindLibraries_SkipsBackups(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for _, rel := range []string{
		"Movies/clip.mkv",
		"backups/Movies/clip.mkv",
		"backups/2026-11-09 06.38/Movies/clip.mkv",
	} {
		if err := fsys.Write(ctx, rel, strings.NewReader("vid"), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}

	theater, err := playback.BuildTheater(ctx, playback.TheaterParams{
		Drives:   map[string]vfs.VFS{"": fsys},
		Readable: func(string, string) bool { return true },
		Queries:  stubPlaybackQuerier{},
		UserID:   1,
	})
	if err != nil {
		t.Fatalf("BuildTheater: %v", err)
	}
	if len(theater.Libraries) != 1 || theater.Libraries[0].RelPath != "Movies" {
		t.Fatalf("libraries = %+v, want only Movies", theater.Libraries)
	}
	if len(theater.Movies) != 1 || theater.Movies[0].RelPath != "Movies/clip.mkv" {
		t.Fatalf("movies = %+v, want only Movies/clip.mkv", theater.Movies)
	}
}
