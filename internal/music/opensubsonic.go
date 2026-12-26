package music

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"math/rand/v2"
	"slices"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// AlbumListType selects the ordering/filter for ListAlbumList (matching
// OpenSubsonic getAlbumList2 types, #3003).
type AlbumListType string

const (
	AlbumListAlphabeticalByName   AlbumListType = "alphabeticalByName"
	AlbumListAlphabeticalByArtist AlbumListType = "alphabeticalByArtist"
	AlbumListNewest               AlbumListType = "newest"
	AlbumListRecent               AlbumListType = "recent"
	AlbumListFrequent             AlbumListType = "frequent"
	AlbumListRandom               AlbumListType = "random"
	AlbumListByYear               AlbumListType = "byYear"
	AlbumListByGenre              AlbumListType = "byGenre"
	AlbumListStarred              AlbumListType = "starred"
	AlbumListHighest              AlbumListType = "highest"
)

// MaxAlbumListLimit caps how many albums one ListAlbumList call can return.
const MaxAlbumListLimit = 500

// CatalogTrack extends Track with file size, mtime, and cover metadata needed
// by OpenSubsonic handlers without altering /api/v1/music JSON responses.
type CatalogTrack struct {
	Track
	Size        int64
	Mtime       int64
	CoverSource string
	CoverKey    string
}

// CatalogAlbum extends Album with cover track ID, genre, creation time,
// per-user play stats, and effective rating for OpenSubsonic album views.
type CatalogAlbum struct {
	Album
	CoverTrackID    int64
	Genre           string
	Created         int64
	MaxTrackID      int64
	PlayCount       int64
	LastPlayedAt    time.Time
	EffectiveRating float64
}

// CatalogArtist extends Artist with a representative track ID for cover art.
type CatalogArtist struct {
	Artist
	CoverTrackID int64
}

// CatalogGenre holds a genre's song and album counts for one caller.
type CatalogGenre struct {
	Name       string
	SongCount  int
	AlbumCount int
}

// TrackPlayStat holds per-user play count and last played timestamp for one track.
type TrackPlayStat struct {
	PlayCount    int64
	LastPlayedAt time.Time
}

// TrackLocation identifies a track by its device serial and canonical path.
type TrackLocation struct {
	Serial  string
	RelPath string
}

type catalogCoverPick struct {
	set      bool
	hasCover bool
	trackID  int64
	serial   string
	relPath  string
}

func (c *catalogCoverPick) consider(row db.MusicTrack) {
	hasCover := row.CoverSource != ""
	better := !c.set ||
		(hasCover && !c.hasCover) ||
		(hasCover == c.hasCover && (row.RelPath < c.relPath || (row.RelPath == c.relPath && row.Serial < c.serial)))
	if better {
		*c = catalogCoverPick{
			set:      true,
			hasCover: hasCover,
			trackID:  row.ID,
			serial:   row.Serial,
			relPath:  row.RelPath,
		}
	}
}

func catalogTrackFromRow(row db.MusicTrack) CatalogTrack {
	return CatalogTrack{
		Track:       trackFromRow(row),
		Size:        row.Size,
		Mtime:       row.Mtime,
		CoverSource: row.CoverSource,
		CoverKey:    row.CoverKey,
	}
}

// GetTrackByID returns the indexed track with ID if it exists and is readable
// by access. Missing and unreadable tracks both return found=false.
func GetTrackByID(ctx context.Context, sqlDB *sql.DB, access accessutil.Access, id int64) (CatalogTrack, bool, error) {
	if id <= 0 {
		return CatalogTrack{}, false, nil
	}
	row, err := db.NewQueries(sqlDB).GetMusicTrackByID(ctx, id)
	if errors.Is(err, sql.ErrNoRows) {
		return CatalogTrack{}, false, nil
	}
	if err != nil {
		return CatalogTrack{}, false, err
	}
	if !readable(access, row) {
		return CatalogTrack{}, false, nil
	}
	return catalogTrackFromRow(row), true, nil
}

// GetAlbumByKey returns the album identified by albumKey and its ordered tracks
// readable by access. Returns found=false when no readable track matches.
func GetAlbumByKey(ctx context.Context, sqlDB *sql.DB, access accessutil.Access, albumKey string) (CatalogAlbum, []CatalogTrack, bool, error) {
	if albumKey == "" {
		return CatalogAlbum{}, nil, false, nil
	}
	rows, err := db.NewQueries(sqlDB).ListMusicTracksByAlbumKey(ctx, albumKey)
	if err != nil {
		return CatalogAlbum{}, nil, false, err
	}
	var (
		album   CatalogAlbum
		tracks  []CatalogTrack
		cover   catalogCoverPick
		firstID int64
	)
	for _, row := range rows {
		if !readable(access, row) {
			continue
		}
		tracks = append(tracks, catalogTrackFromRow(row))
		if firstID == 0 || row.ID < firstID {
			firstID = row.ID
			album.AlbumKey = row.AlbumKey
			album.Title = row.Album
			album.AlbumArtist = row.AlbumArtist
		}
		if album.Genre == "" && row.Genre != "" {
			album.Genre = row.Genre
		}
		if row.Year.Valid && (album.Year == 0 || int(row.Year.Int64) < album.Year) {
			album.Year = int(row.Year.Int64)
		}
		if row.Mtime > album.Created {
			album.Created = row.Mtime
		}
		if row.ID > album.MaxTrackID {
			album.MaxTrackID = row.ID
		}
		album.TrackCount++
		album.DurationMs += row.DurationMs.Int64
		cover.consider(row)
	}
	if len(tracks) == 0 {
		return CatalogAlbum{}, nil, false, nil
	}
	album.CoverSerial = cover.serial
	album.CoverPath = cover.relPath
	if cover.hasCover {
		album.CoverTrackID = cover.trackID
	}
	return album, tracks, true, nil
}

// ListCatalogTracks returns every indexed track readable by access, in ID order.
func ListCatalogTracks(ctx context.Context, sqlDB *sql.DB, access accessutil.Access) ([]CatalogTrack, error) {
	var tracks []CatalogTrack
	err := streamReadable(ctx, sqlDB, access, func(row db.MusicTrack) {
		tracks = append(tracks, catalogTrackFromRow(row))
	})
	if err != nil {
		return nil, err
	}
	return tracks, nil
}

// ListCatalogArtists returns every album artist readable by access, sorted
// case-insensitively by name, with album/track counts and cover track ID.
func ListCatalogArtists(ctx context.Context, sqlDB *sql.DB, access accessutil.Access) ([]CatalogArtist, error) {
	type group struct {
		artist CatalogArtist
		albums map[string]struct{}
		cover  catalogCoverPick
	}
	groups := map[string]*group{}
	err := streamReadable(ctx, sqlDB, access, func(row db.MusicTrack) {
		key := sqlLower(row.AlbumArtist)
		g, seen := groups[key]
		if !seen {
			g = &group{
				artist: CatalogArtist{Artist: Artist{Name: row.AlbumArtist}},
				albums: map[string]struct{}{},
			}
			groups[key] = g
		}
		g.artist.TrackCount++
		g.albums[row.AlbumKey] = struct{}{}
		g.cover.consider(row)
	})
	if err != nil {
		return nil, err
	}
	out := make([]CatalogArtist, 0, len(groups))
	for _, g := range groups {
		g.artist.AlbumCount = len(g.albums)
		g.artist.CoverSerial = g.cover.serial
		g.artist.CoverPath = g.cover.relPath
		if g.cover.hasCover {
			g.artist.CoverTrackID = g.cover.trackID
		}
		out = append(out, g.artist)
	}
	slices.SortFunc(out, func(a, b CatalogArtist) int {
		return cmp.Compare(sqlLower(a.Name), sqlLower(b.Name))
	})
	return out, nil
}

// ListCatalogGenres returns every non-empty genre readable by access with song
// and distinct album counts, sorted case-insensitively by name.
func ListCatalogGenres(ctx context.Context, sqlDB *sql.DB, access accessutil.Access) ([]CatalogGenre, error) {
	type group struct {
		name   string
		songs  int
		albums map[string]struct{}
	}
	groups := map[string]*group{}
	err := streamReadable(ctx, sqlDB, access, func(row db.MusicTrack) {
		if strings.TrimSpace(row.Genre) == "" {
			return
		}
		key := sqlLower(row.Genre)
		g, seen := groups[key]
		if !seen {
			g = &group{name: row.Genre, albums: map[string]struct{}{}}
			groups[key] = g
		}
		g.songs++
		g.albums[row.AlbumKey] = struct{}{}
	})
	if err != nil {
		return nil, err
	}
	out := make([]CatalogGenre, 0, len(groups))
	for _, g := range groups {
		out = append(out, CatalogGenre{
			Name:       g.name,
			SongCount:  g.songs,
			AlbumCount: len(g.albums),
		})
	}
	slices.SortFunc(out, func(a, b CatalogGenre) int {
		return cmp.Compare(sqlLower(a.Name), sqlLower(b.Name))
	})
	return out, nil
}

// GetTrackPlayStats returns a map of the user's play counts and last-played
// timestamps keyed by (serial, relPath).
func GetTrackPlayStats(ctx context.Context, sqlDB *sql.DB, userID int64) (map[TrackLocation]TrackPlayStat, error) {
	if userID <= 0 {
		return map[TrackLocation]TrackPlayStat{}, nil
	}
	rows, err := db.NewQueries(sqlDB).ListMusicPlayHistoryRecent(ctx, userID)
	if err != nil {
		return nil, err
	}
	stats := make(map[TrackLocation]TrackPlayStat, len(rows))
	for _, r := range rows {
		stats[TrackLocation{Serial: r.MusicTrack.Serial, RelPath: r.MusicTrack.RelPath}] = TrackPlayStat{
			PlayCount:    r.PlayCount,
			LastPlayedAt: r.LastPlayedAt.UTC(),
		}
	}
	return stats, nil
}

// ListAlbumListParams configures an access-filtered album listing for
// OpenSubsonic getAlbumList2 and getArtist.
type ListAlbumListParams struct {
	Ctx      context.Context
	DB       *sql.DB
	Access   accessutil.Access
	UserID   int64
	Type     AlbumListType
	Offset   int
	Limit    int
	FromYear int
	ToYear   int
	Genre    string
	// Artist filters albums to one case-insensitive album_artist when non-nil.
	Artist *string
}

// ListAlbumList returns readable albums ordered and filtered according to
// params.Type, with pagination bounded by MaxAlbumListLimit.
func ListAlbumList(params ListAlbumListParams) ([]CatalogAlbum, error) {
	switch params.Type {
	case AlbumListAlphabeticalByName, AlbumListAlphabeticalByArtist,
		AlbumListNewest, AlbumListRecent, AlbumListFrequent,
		AlbumListRandom, AlbumListByYear, AlbumListByGenre,
		AlbumListStarred, AlbumListHighest:
	default:
		return nil, ErrInvalidSort
	}

	userID := params.UserID
	if userID == 0 {
		userID = params.Access.Principal().UserID
	}
	var playStats map[TrackLocation]TrackPlayStat
	if params.Type == AlbumListRecent || params.Type == AlbumListFrequent {
		var err error
		playStats, err = GetTrackPlayStats(params.Ctx, params.DB, userID)
		if err != nil {
			return nil, err
		}
	}
	var userState *UserMusicState
	if params.Type == AlbumListStarred || params.Type == AlbumListHighest {
		var err error
		userState, err = GetUserMusicState(params.Ctx, params.DB, userID)
		if err != nil {
			return nil, err
		}
	}

	albums, err := collectReadableAlbums(params.Ctx, params.DB, params.Access, params.Artist, playStats, userState)
	if err != nil {
		return nil, err
	}

	switch params.Type {
	case AlbumListAlphabeticalByName:
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			return cmp.Or(
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(sqlLower(a.AlbumArtist), sqlLower(b.AlbumArtist)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	case AlbumListAlphabeticalByArtist:
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			return cmp.Or(
				cmp.Compare(sqlLower(a.AlbumArtist), sqlLower(b.AlbumArtist)),
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	case AlbumListNewest:
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			return cmp.Or(
				cmp.Compare(b.Created, a.Created),
				cmp.Compare(b.MaxTrackID, a.MaxTrackID),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	case AlbumListRecent:
		filtered := albums[:0]
		for _, a := range albums {
			if !a.LastPlayedAt.IsZero() {
				filtered = append(filtered, a)
			}
		}
		albums = filtered
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			if !a.LastPlayedAt.Equal(b.LastPlayedAt) {
				if a.LastPlayedAt.After(b.LastPlayedAt) {
					return -1
				}
				return 1
			}
			return cmp.Compare(a.AlbumKey, b.AlbumKey)
		})
	case AlbumListFrequent:
		filtered := albums[:0]
		for _, a := range albums {
			if a.PlayCount > 0 {
				filtered = append(filtered, a)
			}
		}
		albums = filtered
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			if a.PlayCount != b.PlayCount {
				return cmp.Compare(b.PlayCount, a.PlayCount)
			}
			if !a.LastPlayedAt.Equal(b.LastPlayedAt) {
				if a.LastPlayedAt.After(b.LastPlayedAt) {
					return -1
				}
				return 1
			}
			return cmp.Compare(a.AlbumKey, b.AlbumKey)
		})
	case AlbumListRandom:
		rand.Shuffle(len(albums), func(i, j int) {
			albums[i], albums[j] = albums[j], albums[i]
		})
	case AlbumListByYear:
		lo, hi := params.FromYear, params.ToYear
		descending := lo > hi
		if descending {
			lo, hi = hi, lo
		}
		filtered := albums[:0]
		for _, a := range albums {
			if a.Year >= lo && a.Year <= hi {
				filtered = append(filtered, a)
			}
		}
		albums = filtered
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			yearCmp := cmp.Compare(a.Year, b.Year)
			if descending {
				yearCmp = -yearCmp
			}
			return cmp.Or(
				yearCmp,
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	case AlbumListByGenre:
		want := sqlLower(strings.TrimSpace(params.Genre))
		filtered := albums[:0]
		for _, a := range albums {
			if sqlLower(a.Genre) == want {
				filtered = append(filtered, a)
			}
		}
		albums = filtered
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			return cmp.Or(
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(sqlLower(a.AlbumArtist), sqlLower(b.AlbumArtist)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	case AlbumListStarred:
		filtered := albums[:0]
		for _, a := range albums {
			if _, ok := userState.AlbumStarred(a.AlbumKey); ok {
				filtered = append(filtered, a)
			}
		}
		albums = filtered
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			ta, _ := userState.AlbumStarred(a.AlbumKey)
			tb, _ := userState.AlbumStarred(b.AlbumKey)
			if !ta.Equal(tb) {
				if ta.After(tb) {
					return -1
				}
				return 1
			}
			return cmp.Or(
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	case AlbumListHighest:
		filtered := albums[:0]
		for _, a := range albums {
			if a.EffectiveRating > 0 {
				filtered = append(filtered, a)
			}
		}
		albums = filtered
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			return cmp.Or(
				cmp.Compare(b.EffectiveRating, a.EffectiveRating),
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
	}

	limit := params.Limit
	if limit <= 0 {
		limit = 10
	}
	limit = min(limit, MaxAlbumListLimit)
	offset := min(max(params.Offset, 0), len(albums))
	end := min(offset+limit, len(albums))
	return albums[offset:end], nil
}

func collectReadableAlbums(
	ctx context.Context,
	sqlDB *sql.DB,
	access accessutil.Access,
	artistFilter *string,
	playStats map[TrackLocation]TrackPlayStat,
	userState *UserMusicState,
) ([]CatalogAlbum, error) {
	type group struct {
		album     CatalogAlbum
		cover     catalogCoverPick
		ratingSum int
		ratingCnt int
	}
	groups := map[string]*group{}
	err := streamReadable(ctx, sqlDB, access, func(row db.MusicTrack) {
		if artistFilter != nil && sqlLower(row.AlbumArtist) != sqlLower(*artistFilter) {
			return
		}
		g, seen := groups[row.AlbumKey]
		if !seen {
			g = &group{
				album: CatalogAlbum{
					Album: Album{
						AlbumKey:    row.AlbumKey,
						Title:       row.Album,
						AlbumArtist: row.AlbumArtist,
					},
				},
			}
			groups[row.AlbumKey] = g
		}
		a := &g.album
		if a.Genre == "" && row.Genre != "" {
			a.Genre = row.Genre
		}
		if row.Year.Valid && (a.Year == 0 || int(row.Year.Int64) < a.Year) {
			a.Year = int(row.Year.Int64)
		}
		if row.Mtime > a.Created {
			a.Created = row.Mtime
		}
		if row.ID > a.MaxTrackID {
			a.MaxTrackID = row.ID
		}
		a.TrackCount++
		a.DurationMs += row.DurationMs.Int64
		if len(playStats) > 0 {
			if st, ok := playStats[TrackLocation{Serial: row.Serial, RelPath: row.RelPath}]; ok {
				a.PlayCount += st.PlayCount
				if st.LastPlayedAt.After(a.LastPlayedAt) {
					a.LastPlayedAt = st.LastPlayedAt
				}
			}
		}
		if userState != nil {
			if r := userState.TrackRating(row.Serial, row.RelPath); r > 0 {
				g.ratingSum += r
				g.ratingCnt++
			}
		}
		g.cover.consider(row)
	})
	if err != nil {
		return nil, err
	}
	out := make([]CatalogAlbum, 0, len(groups))
	for _, g := range groups {
		g.album.CoverSerial = g.cover.serial
		g.album.CoverPath = g.cover.relPath
		if g.cover.hasCover {
			g.album.CoverTrackID = g.cover.trackID
		}
		if userState != nil {
			if direct := userState.AlbumRating(g.album.AlbumKey); direct > 0 {
				g.album.EffectiveRating = float64(direct)
			} else if g.ratingCnt > 0 {
				g.album.EffectiveRating = float64(g.ratingSum) / float64(g.ratingCnt)
			}
		}
		out = append(out, g.album)
	}
	return out, nil
}

// SearchCatalogParams configures an OpenSubsonic search3 query.
type SearchCatalogParams struct {
	Ctx          context.Context
	DB           *sql.DB
	Access       accessutil.Access
	Query        string
	ArtistCount  int
	ArtistOffset int
	AlbumCount   int
	AlbumOffset  int
	SongCount    int
	SongOffset   int
}

// SearchCatalogResult holds paginated artists, albums, and songs readable by
// the caller.
type SearchCatalogResult struct {
	Artists []CatalogArtist
	Albums  []CatalogAlbum
	Songs   []CatalogTrack
}

// SearchCatalog searches readable artists, albums, and songs. An empty query
// (or OpenSubsonic's literal `""` full-sync query) returns paginated lists of
// all readable artists, albums, and songs.
func SearchCatalog(params SearchCatalogParams) (SearchCatalogResult, error) {
	q := strings.TrimSpace(params.Query)
	if q == `""` || q == "''" {
		q = ""
	}
	needle := strings.ToLower(q)

	var res SearchCatalogResult
	if params.ArtistCount > 0 {
		artists, err := ListCatalogArtists(params.Ctx, params.DB, params.Access)
		if err != nil {
			return SearchCatalogResult{}, err
		}
		if needle != "" {
			matched := artists[:0]
			for _, a := range artists {
				if strings.Contains(strings.ToLower(a.Name), needle) {
					matched = append(matched, a)
				}
			}
			artists = matched
		}
		res.Artists = slicePage(artists, params.ArtistOffset, params.ArtistCount)
	}

	if params.AlbumCount > 0 {
		albums, err := collectReadableAlbums(params.Ctx, params.DB, params.Access, nil, nil, nil)
		if err != nil {
			return SearchCatalogResult{}, err
		}
		if needle != "" {
			matched := albums[:0]
			for _, a := range albums {
				if strings.Contains(strings.ToLower(a.Title), needle) ||
					strings.Contains(strings.ToLower(a.AlbumArtist), needle) {
					matched = append(matched, a)
				}
			}
			albums = matched
		}
		slices.SortFunc(albums, func(a, b CatalogAlbum) int {
			return cmp.Or(
				cmp.Compare(sqlLower(a.Title), sqlLower(b.Title)),
				cmp.Compare(sqlLower(a.AlbumArtist), sqlLower(b.AlbumArtist)),
				cmp.Compare(a.AlbumKey, b.AlbumKey),
			)
		})
		res.Albums = slicePage(albums, params.AlbumOffset, params.AlbumCount)
	}

	if params.SongCount > 0 {
		songs, err := searchCatalogSongs(params.Ctx, params.DB, params.Access, needle, params.SongOffset, params.SongCount)
		if err != nil {
			return SearchCatalogResult{}, err
		}
		res.Songs = songs
	}

	return res, nil
}

func searchCatalogSongs(ctx context.Context, sqlDB *sql.DB, access accessutil.Access, needle string, offset, limit int) ([]CatalogTrack, error) {
	if needle == "" {
		tracks, err := ListCatalogTracks(ctx, sqlDB, access)
		if err != nil {
			return nil, err
		}
		return slicePage(tracks, offset, limit), nil
	}
	// Use PostgreSQL FTS first so stemmed/accent-folded searches match Quark's
	// own Music search; fall back to case-insensitive substring matching if
	// FTS finds nothing (for partial-word queries in Subsonic apps).
	const ftsBatch = 200
	var matched []CatalogTrack
	seen := map[int64]struct{}{}
	for ftsOffset := 0; len(matched) < offset+limit; ftsOffset += ftsBatch {
		hits, err := db.SearchMusicTracks(ctx, sqlDB, db.SearchMusicParams{
			Query:  needle,
			Limit:  ftsBatch,
			Offset: ftsOffset,
		})
		if err != nil {
			return nil, err
		}
		for _, h := range hits {
			if !readable(access, h.Track) {
				continue
			}
			if _, ok := seen[h.Track.ID]; ok {
				continue
			}
			seen[h.Track.ID] = struct{}{}
			matched = append(matched, catalogTrackFromRow(h.Track))
		}
		if len(hits) < ftsBatch {
			break
		}
	}
	if len(matched) > 0 {
		return slicePage(matched, offset, limit), nil
	}
	var sub []CatalogTrack
	err := streamReadable(ctx, sqlDB, access, func(row db.MusicTrack) {
		if strings.Contains(strings.ToLower(row.Title), needle) ||
			strings.Contains(strings.ToLower(row.Artist), needle) ||
			strings.Contains(strings.ToLower(row.AlbumArtist), needle) ||
			strings.Contains(strings.ToLower(row.Album), needle) ||
			strings.Contains(strings.ToLower(row.Genre), needle) {
			sub = append(sub, catalogTrackFromRow(row))
		}
	})
	if err != nil {
		return nil, err
	}
	return slicePage(sub, offset, limit), nil
}

func slicePage[T any](all []T, offset, limit int) []T {
	if limit <= 0 || len(all) == 0 {
		return []T{}
	}
	offset = min(max(offset, 0), len(all))
	end := min(offset+limit, len(all))
	return all[offset:end]
}
