package db_test

// cspell:ignore Antonín Dvořák fuoco

import (
	"context"
	"database/sql"
	"errors"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
)

type seedTrack struct {
	serial      string
	relPath     string
	title       string
	artist      string
	albumArtist string
	album       string
	genre       string
	year        int64
	durationMs  int64
	addedAt     time.Time
	composer    string
	workTitle   string
	conductor   string
	catalogNo   string
}

func seedSmartPlaylistFixture(t *testing.T, sqlDB *sql.DB, now time.Time) (aliceID, bobID int64) {
	t.Helper()
	ctx := context.Background()
	q := db.NewQueries(sqlDB)

	alice, err := q.CreateUser(ctx, db.CreateUserParams{
		Username:     "alice",
		PasswordHash: "hash",
	})
	if err != nil {
		t.Fatalf("create alice: %v", err)
	}
	bob, err := q.CreateUser(ctx, db.CreateUserParams{
		Username:     "bob",
		PasswordHash: "hash",
	})
	if err != nil {
		t.Fatalf("create bob: %v", err)
	}

	tracks := []seedTrack{
		{
			relPath: "users/alice/Music/Jazz/So What.flac",
			title:   "So What", artist: "Miles Davis", albumArtist: "Miles Davis",
			album: "Kind of Blue", genre: "Jazz", year: 1959, durationMs: 562000,
			addedAt: now.Add(-5 * 24 * time.Hour),
		},
		{
			relPath: "users/alice/Music/Soul/Superstition.mp3",
			title:   "Superstition", artist: "Stevie Wonder", albumArtist: "Stevie Wonder",
			album: "Talking Book", genre: "Soul", year: 1972, durationMs: 266000,
			addedAt: now.Add(-45 * 24 * time.Hour),
		},
		{
			relPath: "users/alice/Music/Rock/Acoustic Rain.opus",
			title:   "Acoustic Rain", artist: "The Clouds", albumArtist: "The Clouds",
			album: "Storms", genre: "Rock", year: 2021, durationMs: 185000,
			addedAt: now.Add(-120 * 24 * time.Hour),
		},
		{
			relPath: "users/bob/Music/Classical/New World.flac",
			title:   "Allegro con fuoco", artist: "Berlin Phil", albumArtist: "Antonín Dvořák",
			album: "Symphony No. 9", genre: "Classical", year: 1964, durationMs: 680000,
			addedAt:  now.Add(-10 * 24 * time.Hour),
			composer: "Antonín Dvořák", workTitle: "Symphony No. 9", conductor: "Herbert von Karajan", catalogNo: "Op. 95",
		},
		{
			relPath: "users/bob/Music/Pop/Untagged Year.m4a",
			title:   "Mystery Track", artist: "Unknown", albumArtist: "Unknown",
			album: "Demos", genre: "Pop", year: 0, durationMs: 90000,
			addedAt: now.Add(-200 * 24 * time.Hour),
		},
		{
			serial: "usb-1", relPath: "Live/Blue Train.flac",
			title: "Blue Train", artist: "John Coltrane", albumArtist: "John Coltrane",
			album: "Blue Train", genre: "Jazz", year: 1958, durationMs: 643000,
			addedAt: now.Add(-2 * 24 * time.Hour),
		},
	}

	for _, tr := range tracks {
		var year sql.NullInt64
		if tr.year > 0 {
			year = sql.NullInt64{Int64: tr.year, Valid: true}
		}
		row, err := q.UpsertMusicTrack(ctx, db.UpsertMusicTrackParams{
			Serial: tr.serial, RelPath: tr.relPath, Size: 1024, Mtime: tr.addedAt.Unix(),
			ScannerVersion: 3, Title: tr.title, Artist: tr.artist, AlbumArtist: tr.albumArtist,
			Album: tr.album, AlbumKey: tr.album, Genre: tr.genre, Year: year,
			DurationMs: sql.NullInt64{Int64: tr.durationMs, Valid: true}, DurationExact: 1,
			Composer: tr.composer, WorkTitle: tr.workTitle, Conductor: tr.conductor, CatalogNo: tr.catalogNo,
		})
		if err != nil {
			t.Fatalf("upsert %s: %v", tr.relPath, err)
		}
		if _, err := sqlDB.ExecContext(ctx, `UPDATE music_tracks SET added_at = $1 WHERE id = $2`, tr.addedAt, row.ID); err != nil {
			t.Fatalf("set added_at: %v", err)
		}
	}

	// Alice's play history:
	// - So What: played 5 times, 3 days ago
	// - Superstition: played 2 times, 60 days ago
	// - New World: played 10 times, 100 days ago
	// - Acoustic Rain, Mystery Track, Blue Train: never played
	for _, p := range []struct {
		serial, path string
		count        int64
		playedAt     time.Time
	}{
		{"", "users/alice/Music/Jazz/So What.flac", 5, now.Add(-3 * 24 * time.Hour)},
		{"", "users/alice/Music/Soul/Superstition.mp3", 2, now.Add(-60 * 24 * time.Hour)},
		{"", "users/bob/Music/Classical/New World.flac", 10, now.Add(-100 * 24 * time.Hour)},
	} {
		if _, err := sqlDB.ExecContext(ctx,
			`INSERT INTO music_play_history (user_id, serial, rel_path, play_count, last_played_at) VALUES ($1, $2, $3, $4, $5)`,
			alice.ID, p.serial, p.path, p.count, p.playedAt,
		); err != nil {
			t.Fatalf("insert play history: %v", err)
		}
	}

	// Bob's play history (must never leak into Alice's smart playlists):
	if _, err := sqlDB.ExecContext(ctx,
		`INSERT INTO music_play_history (user_id, serial, rel_path, play_count, last_played_at) VALUES ($1, '', 'users/bob/Music/Pop/Untagged Year.m4a', 99, $2)`,
		bob.ID, now.Add(-1*time.Hour),
	); err != nil {
		t.Fatalf("insert bob play history: %v", err)
	}

	// Alice's ratings: So What = 5, Superstition = 4, Acoustic Rain = 2, New World = 5.
	for _, r := range []struct {
		serial, path string
		rating       int64
	}{
		{"", "users/alice/Music/Jazz/So What.flac", 5},
		{"", "users/alice/Music/Soul/Superstition.mp3", 4},
		{"", "users/alice/Music/Rock/Acoustic Rain.opus", 2},
		{"", "users/bob/Music/Classical/New World.flac", 5},
	} {
		if err := q.UpsertMusicRating(ctx, db.UpsertMusicRatingParams{
			UserID: alice.ID, ItemKind: "track", Serial: r.serial, ItemKey: r.path, Rating: r.rating, UpdatedAt: now,
		}); err != nil {
			t.Fatalf("upsert rating: %v", err)
		}
	}
	// Bob rates Mystery Track = 5 (isolated from Alice).
	if err := q.UpsertMusicRating(ctx, db.UpsertMusicRatingParams{
		UserID: bob.ID, ItemKind: "track", Serial: "", ItemKey: "users/bob/Music/Pop/Untagged Year.m4a", Rating: 5, UpdatedAt: now,
	}); err != nil {
		t.Fatalf("upsert bob rating: %v", err)
	}

	// Alice favorites: So What, Blue Train.
	for _, f := range []struct{ serial, path string }{
		{"", "users/alice/Music/Jazz/So What.flac"},
		{"usb-1", "Live/Blue Train.flac"},
	} {
		if err := q.StarMusicItem(ctx, db.StarMusicItemParams{
			UserID: alice.ID, ItemKind: "track", Serial: f.serial, ItemKey: f.path, StarredAt: now,
		}); err != nil {
			t.Fatalf("star: %v", err)
		}
	}

	return alice.ID, bob.ID
}

func rowTitles(rows []db.SmartPlaylistRow) []string {
	out := make([]string, len(rows))
	for i, r := range rows {
		out[i] = r.Track.Title
	}
	return out
}

func TestSmartPlaylistRulesAndCombinations(t *testing.T) {
	t.Parallel()
	database := dbtest.NewDB(t)
	now := time.Date(2026, 12, 24, 12, 0, 0, 0, time.UTC)
	aliceID, bobID := seedSmartPlaylistFixture(t, database.Db, now)
	ctx := context.Background()

	eval := func(spec db.SmartPlaylistSpec, userID int64) db.EvaluateSmartPlaylistResult {
		t.Helper()
		res, err := db.EvaluateSmartPlaylist(ctx, database.Db, db.EvaluateSmartPlaylistParams{
			Spec:         spec,
			UserID:       userID,
			Unrestricted: true,
			Limit:        50,
			Now:          now,
		})
		if err != nil {
			t.Fatalf("EvaluateSmartPlaylist(%+v): %v", spec, err)
		}
		return res
	}

	cases := []struct {
		name string
		spec db.SmartPlaylistSpec
		want []string
	}{
		{
			name: "genre is case-insensitive",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "genre", Op: "is", Value: "jazz"}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Blue Train", "So What"},
		},
		{
			name: "genre in list",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "genre", Op: "in", Value: []string{"Jazz", "Soul"}}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Blue Train", "So What", "Superstition"},
		},
		{
			name: "year between",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "year", Op: "between", Value: []int{1958, 1965}}},
				Sort:  db.SmartPlaylistSort{Field: "year", Order: "asc"},
			},
			want: []string{"Blue Train", "So What", "Allegro con fuoco"},
		},
		{
			name: "year isEmpty",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "year", Op: "isEmpty"}},
			},
			want: []string{"Mystery Track"},
		},
		{
			name: "rating gte 4",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "rating", Op: "gte", Value: 4}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Allegro con fuoco", "So What", "Superstition"},
		},
		{
			name: "rating unrated",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "rating", Op: "unrated"}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Blue Train", "Mystery Track"},
		},
		{
			name: "loved is true",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "loved", Op: "is", Value: true}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Blue Train", "So What"},
		},
		{
			name: "lastPlayed inLastDays 30",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "lastPlayed", Op: "inLastDays", Value: 30}},
			},
			want: []string{"So What"},
		},
		{
			name: "lastPlayed notInLastDays 30 includes never played",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "lastPlayed", Op: "notInLastDays", Value: 30}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Acoustic Rain", "Allegro con fuoco", "Blue Train", "Mystery Track", "Superstition"},
		},
		{
			name: "lastPlayed never",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "lastPlayed", Op: "never"}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Acoustic Rain", "Blue Train", "Mystery Track"},
		},
		{
			name: "playCount is 0",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "playCount", Op: "is", Value: 0}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Acoustic Rain", "Blue Train", "Mystery Track"},
		},
		{
			name: "playCount gte 5",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "playCount", Op: "gte", Value: 5}},
				Sort:  db.SmartPlaylistSort{Field: "playCount", Order: "desc"},
			},
			want: []string{"Allegro con fuoco", "So What"},
		},
		{
			name: "addedAt inLastDays 14 sorted newest first",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "addedAt", Op: "inLastDays", Value: 14}},
				Sort:  db.SmartPlaylistSort{Field: "addedAt", Order: "desc"},
			},
			want: []string{"Blue Train", "So What", "Allegro con fuoco"},
		},
		{
			name: "diacritic folded contains on composer",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "composer", Op: "contains", Value: "Dvorak"}},
			},
			want: []string{"Allegro con fuoco"},
		},
		{
			name: "contains on title uses trigram index",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "title", Op: "contains", Value: "acoustic"}},
			},
			want: []string{"Acoustic Rain"},
		},
		{
			name: "durationSec gte 600",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "durationSec", Op: "gte", Value: 600}},
				Sort:  db.SmartPlaylistSort{Field: "durationSec", Order: "desc"},
			},
			want: []string{"Allegro con fuoco", "Blue Train"},
		},
		{
			name: "folder under",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "folder", Op: "under", Value: "users/alice/Music"}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Acoustic Rain", "So What", "Superstition"},
		},
		{
			name: "format is flac",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "format", Op: "is", Value: "flac"}},
				Sort:  db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Allegro con fuoco", "Blue Train", "So What"},
		},
		{
			name: "combined nested group: (Jazz OR Soul) AND 1958-1975 AND rating>=4 AND not played in 30 days",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{
					{
						Match: "any",
						Rules: []db.SmartPlaylistNode{
							{Field: "genre", Op: "is", Value: "Jazz"},
							{Field: "genre", Op: "is", Value: "Soul"},
						},
					},
					{Field: "year", Op: "between", Value: []int{1958, 1975}},
					{Field: "rating", Op: "gte", Value: 4},
					{Field: "lastPlayed", Op: "notInLastDays", Value: 30},
				},
			},
			want: []string{"Superstition"},
		},
		{
			name: "match any across different user-state tables",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "any",
				Rules: []db.SmartPlaylistNode{
					{Field: "loved", Op: "is", Value: true},
					{Field: "playCount", Op: "gte", Value: 10},
				},
				Sort: db.SmartPlaylistSort{Field: "title", Order: "asc"},
			},
			want: []string{"Allegro con fuoco", "Blue Train", "So What"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := eval(tc.spec, aliceID)
			titles := rowTitles(got.Rows)
			if !slices.Equal(titles, tc.want) {
				t.Errorf("got %v (total=%d), want %v", titles, got.Total, tc.want)
			}
		})
	}

	// Verify per-user isolation: Bob's rating=5 returns only Bob's rated track.
	bobRated := eval(db.SmartPlaylistSpec{
		Version: 1, Match: "all",
		Rules: []db.SmartPlaylistNode{{Field: "rating", Op: "is", Value: 5}},
	}, bobID)
	if !slices.Equal(rowTitles(bobRated.Rows), []string{"Mystery Track"}) {
		t.Errorf("bob rating=5 = %v, want [Mystery Track]", rowTitles(bobRated.Rows))
	}

	// Verify non-admin access prefix pushdown isolates Bob to users/bob only.
	bobScoped, err := db.EvaluateSmartPlaylist(ctx, database.Db, db.EvaluateSmartPlaylistParams{
		Spec: db.SmartPlaylistSpec{
			Version: 1, Match: "all",
			Sort: db.SmartPlaylistSort{Field: "title", Order: "asc"},
		},
		UserID:        bobID,
		Unrestricted:  false,
		ReadableRoots: []db.SmartPlaylistPathRoot{{Serial: "", Prefix: "users/bob"}},
		Limit:         50,
		Now:           now,
	})
	if err != nil {
		t.Fatalf("bobScoped: %v", err)
	}
	if !slices.Equal(rowTitles(bobScoped.Rows), []string{"Allegro con fuoco", "Mystery Track"}) {
		t.Errorf("bobScoped = %v, want Bob's 2 tracks only", rowTitles(bobScoped.Rows))
	}

	// Verify deterministic seeded random pagination has zero duplicates across pages.
	page1, err := db.EvaluateSmartPlaylist(ctx, database.Db, db.EvaluateSmartPlaylistParams{
		Spec:         db.SmartPlaylistSpec{Version: 1, Match: "all", Sort: db.SmartPlaylistSort{Field: "random"}},
		UserID:       aliceID,
		Unrestricted: true,
		Offset:       0,
		Limit:        3,
		Seed:         42,
		Now:          now,
	})
	if err != nil {
		t.Fatalf("random page1: %v", err)
	}
	page2, err := db.EvaluateSmartPlaylist(ctx, database.Db, db.EvaluateSmartPlaylistParams{
		Spec:         db.SmartPlaylistSpec{Version: 1, Match: "all", Sort: db.SmartPlaylistSort{Field: "random"}},
		UserID:       aliceID,
		Unrestricted: true,
		Offset:       3,
		Limit:        3,
		Seed:         42,
		Now:          now,
	})
	if err != nil {
		t.Fatalf("random page2: %v", err)
	}
	combined := append(rowTitles(page1.Rows), rowTitles(page2.Rows)...)
	slices.Sort(combined)
	if len(combined) != 6 || len(slices.Compact(combined)) != 6 {
		t.Errorf("seeded random pagination had duplicates or missing rows: %v", combined)
	}

	// Verify limit.minutes stops cleanly.
	minLimited := eval(db.SmartPlaylistSpec{
		Version: 1, Match: "all",
		Sort:  db.SmartPlaylistSort{Field: "durationSec", Order: "desc"},
		Limit: db.SmartPlaylistLimit{Tracks: 50, Minutes: 20},
	}, aliceID)
	// Allegro (680s = 11.3m) + Blue Train (643s = 10.7m) > 20m -> should keep 1 track (680s).
	if len(minLimited.Rows) != 1 || minLimited.Rows[0].Track.Title != "Allegro con fuoco" {
		t.Errorf("minutes limit got %v, want [Allegro con fuoco]", rowTitles(minLimited.Rows))
	}
}

func TestSmartPlaylistValidationRejectsUnsafeSpecs(t *testing.T) {
	t.Parallel()
	badSpecs := []struct {
		name string
		spec db.SmartPlaylistSpec
	}{
		{
			name: "sql injection in field name",
			spec: db.SmartPlaylistSpec{Version: 1, Match: "all", Rules: []db.SmartPlaylistNode{{Field: "genre; DROP TABLE users;--", Op: "is", Value: "Jazz"}}},
		},
		{
			name: "unknown operator",
			spec: db.SmartPlaylistSpec{Version: 1, Match: "all", Rules: []db.SmartPlaylistNode{{Field: "genre", Op: "regex", Value: ".*"}}},
		},
		{
			name: "rating out of bounds",
			spec: db.SmartPlaylistSpec{Version: 1, Match: "all", Rules: []db.SmartPlaylistNode{{Field: "rating", Op: "is", Value: 6}}},
		},
		{
			name: "unsupported format",
			spec: db.SmartPlaylistSpec{Version: 1, Match: "all", Rules: []db.SmartPlaylistNode{{Field: "format", Op: "is", Value: "exe"}}},
		},
		{
			name: "folder traversal",
			spec: db.SmartPlaylistSpec{Version: 1, Match: "all", Rules: []db.SmartPlaylistNode{{Field: "folder", Op: "under", Value: "../etc"}}},
		},
		{
			name: "nesting depth exceeded",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{
					Match: "any",
					Rules: []db.SmartPlaylistNode{{
						Match: "all",
						Rules: []db.SmartPlaylistNode{{Field: "genre", Op: "is", Value: "Jazz"}},
					}},
				}},
			},
		},
		{
			name: "limit exceeds max",
			spec: db.SmartPlaylistSpec{Version: 1, Match: "all", Limit: db.SmartPlaylistLimit{Tracks: 20000}},
		},
		{
			name: "unknown sort field",
			spec: db.SmartPlaylistSpec{Version: 1, Match: "all", Sort: db.SmartPlaylistSort{Field: "evil_col"}},
		},
	}

	for _, tc := range badSpecs {
		t.Run(tc.name, func(t *testing.T) {
			err := db.ValidateSmartPlaylistSpec(tc.spec)
			var valErr db.SmartPlaylistValidationError
			if !errors.As(err, &valErr) {
				t.Errorf("ValidateSmartPlaylistSpec(%s) = %v, want SmartPlaylistValidationError", tc.name, err)
			}
		})
	}
}

// maxPlaylistPages is how many 8 KiB pages one evaluation may read from a library
// of 100,000 tracks. The tracks fill 3,900 pages, and the workloads below read 900
// to 7,900, because an index scan can visit a page more than once.
const maxPlaylistPages = 10_000

// sharedPages matches the first counts in a plan. They are those of its top node,
// which include every node below it.
var sharedPages = regexp.MustCompile(`Buffers: shared(?: hit=(\d+))?(?: read=(\d+))?`)

// pagesRead is how many pages a query read, whether PostgreSQL had them in memory
// or not. Unlike the time it took, that does not depend on the machine.
func pagesRead(t *testing.T, plan string) int {
	t.Helper()
	counts := sharedPages.FindStringSubmatch(plan)
	if counts == nil {
		t.Fatalf("no page counts in the plan:\n%s", plan)
	}
	hit, _ := strconv.Atoi(counts[1])
	read, _ := strconv.Atoi(counts[2])
	return hit + read
}

// TestSmartPlaylistPerformance100k verifies that smart playlist evaluation
// stays fast on a 100,000-track PostgreSQL library using the indexes installed
// by 122_smart_playlists.
func TestSmartPlaylistPerformance100k(t *testing.T) {
	t.Parallel()
	if testing.Short() {
		t.Skip("skipping 100k-track performance test in -short mode")
	}
	database := dbtest.NewDB(t)
	ctx := context.Background()
	now := time.Now().UTC()

	user, err := database.Queries.CreateUser(ctx, db.CreateUserParams{
		Username:     "listener",
		PasswordHash: "hash",
	})
	if err != nil {
		t.Fatalf("create user: %v", err)
	}

	// Bulk-generate 100,000 tracks, 2,000 play history rows, 1,000 ratings, and
	// 500 favorites directly inside PostgreSQL so setup takes ~1-2s.
	const totalTracks = 100000
	if _, err := database.Db.ExecContext(ctx, `
		INSERT INTO music_tracks (
			serial, rel_path, size, mtime, scanner_version,
			title, artist, album_artist, album, album_key, genre,
			track_no, disc_no, year, duration_ms, duration_exact,
			cover_source, cover_key, added_at
		)
		SELECT
			'',
			CASE WHEN g % 7 = 0 THEN 'users/member/Music/' ELSE 'users/listener/Music/' END
				|| 'Album_' || (g / 12) || '/Track_' || g || '.flac',
			5000000,
			EXTRACT(EPOCH FROM ($1::timestamptz - (g % 730) * INTERVAL '1 day'))::bigint,
			3,
			CASE WHEN g % 250 = 0 THEN 'Acoustic Sunrise ' || g ELSE 'Song Title ' || g END,
			'Artist ' || (g % 500),
			'Artist ' || (g % 500),
			'Album ' || (g / 12),
			'key-' || (g / 12),
			(ARRAY['Rock','Jazz','Classical','Soul','Electronic','Folk','Pop','Ambient','Blues','Hip-Hop'])[1 + (g % 10)],
			1 + (g % 12),
			1,
			1955 + (g % 70),
			120000 + (g % 360) * 1000,
			1,
			'',
			'',
			$1::timestamptz - (g % 730) * INTERVAL '1 day'
		FROM generate_series(1, $2) AS g
	`, now, totalTracks); err != nil {
		t.Fatalf("seed 100k tracks: %v", err)
	}

	if _, err := database.Db.ExecContext(ctx, `
		INSERT INTO music_play_history (user_id, serial, rel_path, play_count, last_played_at)
		SELECT
			$1,
			serial,
			rel_path,
			1 + (id % 25),
			$2::timestamptz - (id % 180) * INTERVAL '1 day'
		FROM music_tracks
		WHERE id % 50 = 0
	`, user.ID, now); err != nil {
		t.Fatalf("seed play history: %v", err)
	}

	if _, err := database.Db.ExecContext(ctx, `
		INSERT INTO music_ratings (user_id, item_kind, serial, item_key, rating, updated_at)
		SELECT
			$1,
			'track',
			serial,
			rel_path,
			1 + ((id / 100) % 5),
			$2
		FROM music_tracks
		WHERE id % 100 = 0
	`, user.ID, now); err != nil {
		t.Fatalf("seed ratings: %v", err)
	}

	if _, err := database.Db.ExecContext(ctx, `
		INSERT INTO music_favorites (user_id, item_kind, serial, item_key, starred_at)
		SELECT
			$1,
			'track',
			serial,
			rel_path,
			$2
		FROM music_tracks
		WHERE id % 200 = 0
	`, user.ID, now); err != nil {
		t.Fatalf("seed favorites: %v", err)
	}

	if _, err := database.Db.ExecContext(ctx, `ANALYZE music_tracks, music_play_history, music_ratings, music_favorites`); err != nil {
		t.Fatalf("analyze: %v", err)
	}

	workloads := []struct {
		name           string
		spec           db.SmartPlaylistSpec
		unrestricted   bool
		roots          []db.SmartPlaylistPathRoot
		forbidTrackSeq bool
		wantIndex      string
	}{
		{
			name: "favorites",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "loved", Op: "is", Value: true}},
				Sort:  db.SmartPlaylistSort{Field: "lastPlayed", Order: "desc"},
				Limit: db.SmartPlaylistLimit{Tracks: 500},
			},
			unrestricted:   true,
			forbidTrackSeq: true,
		},
		{
			name: "recently_added",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "addedAt", Op: "inLastDays", Value: 30}},
				Sort:  db.SmartPlaylistSort{Field: "addedAt", Order: "desc"},
				Limit: db.SmartPlaylistLimit{Tracks: 200},
			},
			unrestricted:   true,
			forbidTrackSeq: true,
			wantIndex:      "idx_music_tracks_added_at",
		},
		{
			name: "1970s_jazz",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{
					{Field: "genre", Op: "is", Value: "Jazz"},
					{Field: "year", Op: "between", Value: []int{1970, 1979}},
				},
				Limit: db.SmartPlaylistLimit{Tracks: 500},
			},
			unrestricted:   true,
			forbidTrackSeq: true,
		},
		{
			name: "forgotten_favorites",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{
					{Field: "rating", Op: "gte", Value: 4},
					{Field: "lastPlayed", Op: "notInLastDays", Value: 90},
				},
				Limit: db.SmartPlaylistLimit{Tracks: 100},
			},
			unrestricted:   true,
			forbidTrackSeq: true,
		},
		{
			name: "played_last_month",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "lastPlayed", Op: "inLastDays", Value: 30}},
				Sort:  db.SmartPlaylistSort{Field: "lastPlayed", Order: "desc"},
				Limit: db.SmartPlaylistLimit{Tracks: 200},
			},
			unrestricted:   true,
			forbidTrackSeq: true,
		},
		{
			name: "unplayed_songs",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "playCount", Op: "is", Value: 0}},
				Sort:  db.SmartPlaylistSort{Field: "addedAt", Order: "desc"},
				Limit: db.SmartPlaylistLimit{Tracks: 200},
			},
			unrestricted:   true,
			forbidTrackSeq: true,
			wantIndex:      "idx_music_tracks_added_at",
		},
		{
			name: "contains_trgm",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "title", Op: "contains", Value: "acoustic"}},
				Limit: db.SmartPlaylistLimit{Tracks: 200},
			},
			unrestricted:   true,
			forbidTrackSeq: true,
			wantIndex:      "idx_music_tracks_search_trgm",
		},
		{
			name: "non_admin_prefix_pushdown",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Rules: []db.SmartPlaylistNode{{Field: "genre", Op: "is", Value: "Jazz"}},
				Sort:  db.SmartPlaylistSort{Field: "addedAt", Order: "desc"},
				Limit: db.SmartPlaylistLimit{Tracks: 100},
			},
			unrestricted:   false,
			roots:          []db.SmartPlaylistPathRoot{{Serial: "", Prefix: "users/member/Music"}},
			forbidTrackSeq: true,
		},
		{
			name: "random_100",
			spec: db.SmartPlaylistSpec{
				Version: 1, Match: "all",
				Sort:  db.SmartPlaylistSort{Field: "random"},
				Limit: db.SmartPlaylistLimit{Tracks: 100},
			},
			unrestricted: true,
		},
	}

	for _, w := range workloads {
		t.Run(w.name, func(t *testing.T) {
			params := db.EvaluateSmartPlaylistParams{
				Spec:          w.spec,
				UserID:        user.ID,
				Unrestricted:  w.unrestricted,
				ReadableRoots: w.roots,
				Limit:         100,
				Seed:          7,
				Now:           now,
			}
			res, err := db.EvaluateSmartPlaylist(ctx, database.Db, params)
			if err != nil {
				t.Fatalf("eval: %v", err)
			}
			if res.Total == 0 || len(res.Rows) == 0 {
				t.Fatalf("expected matches on 100k library, got total=%d rows=%d", res.Total, len(res.Rows))
			}

			plan, err := db.ExplainSmartPlaylist(ctx, database.Db, params)
			if err != nil {
				t.Fatalf("explain: %v", err)
			}
			pages := pagesRead(t, plan)
			t.Logf("%s: total=%d rows=%d pages=%d", w.name, res.Total, len(res.Rows), pages)
			if w.forbidTrackSeq && strings.Contains(plan, "Seq Scan on music_tracks") {
				t.Errorf("%s: unexpected full sequential scan on 100k music_tracks:\n%s", w.name, plan)
			}
			if w.wantIndex != "" && !strings.Contains(plan, w.wantIndex) {
				t.Errorf("%s: expected plan to use %s, got:\n%s", w.name, w.wantIndex, plan)
			}
			if pages > maxPlaylistPages {
				t.Errorf("%s: read %d pages, more than %d\nplan:\n%s", w.name, pages, maxPlaylistPages, plan)
			}
		})
	}
}
