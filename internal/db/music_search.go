package db

import (
	"context"
	"database/sql"
	"fmt"
	"regexp"
	"strings"
)

// MusicMatch is one music search hit.
type MusicMatch struct {
	Track   MusicTrack
	Snippet string
}

// SearchMusicParams is one page of a music search.
type SearchMusicParams struct {
	// Query is the search text as the user typed it. Plain text is searched as
	// one phrase; FTS5 syntax (quotes, column filters, AND, OR, NOT) is honored
	// on SQLite and translated on PostgreSQL.
	Query  string
	Limit  int
	Offset int
}

// SearchMusicTracks runs a full-text search over music_tracks and returns up
// to Limit matches, best ranked first, after the first Offset.
//
// Raw SQL rather than sqlc, and one statement per engine, mirroring
// SearchContent: nothing outside this package branches on the engine. On
// SQLite it queries music_tracks_fts (036_music_library). On PostgreSQL it
// uses the music_search text search configuration and GIN index from
// 066_music_search, ranked with ts_rank and excerpted with ts_headline.
func SearchMusicTracks(ctx context.Context, sqlDB *sql.DB, params SearchMusicParams) ([]MusicMatch, error) {
	var rows *sql.Rows
	var err error
	if BackendOf(sqlDB) == Postgres {
		query, args, ok := buildPostgresMusicQuery(params.Query, params.Limit, params.Offset)
		if !ok {
			return []MusicMatch{}, nil
		}
		rows, err = sqlDB.QueryContext(ctx, query, args...)
	} else {
		rows, err = sqlDB.QueryContext(ctx, sqliteMusicSearch, FTS5Query(params.Query), params.Limit, params.Offset)
	}
	if err != nil {
		return nil, fmt.Errorf("music search: %w", err)
	}
	defer func() { _ = rows.Close() }()

	results := []MusicMatch{}
	for rows.Next() {
		var t MusicTrack
		var snippet string
		if err := rows.Scan(
			&t.ID, &t.Serial, &t.RelPath, &t.Size, &t.Mtime, &t.ScannerVersion,
			&t.Title, &t.Artist, &t.AlbumArtist, &t.Album, &t.AlbumKey, &t.Genre,
			&t.TrackNo, &t.DiscNo, &t.Year, &t.DurationMs, &t.DurationExact,
			&t.CoverSource, &t.CoverKey,
			&snippet,
		); err != nil {
			return nil, fmt.Errorf("scan music search result: %w", err)
		}
		results = append(results, MusicMatch{Track: t, Snippet: snippet})
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("music search: %w", err)
	}
	return results, nil
}

// sqliteMusicSearch is SearchMusicTracks' statement on SQLite.
const sqliteMusicSearch = `
	SELECT
	    t.id, t.serial, t.rel_path, t.size, t.mtime, t.scanner_version,
	    t.title, t.artist, t.album_artist, t.album, t.album_key, t.genre,
	    t.track_no, t.disc_no, t.year, t.duration_ms, t.duration_exact,
	    t.cover_source, t.cover_key,
	    snippet(music_tracks_fts, -1, '<b>', '</b>', '…', 12) AS snippet
	FROM music_tracks_fts
	JOIN music_tracks t ON t.id = music_tracks_fts.rowid
	WHERE music_tracks_fts MATCH ?
	ORDER BY rank, t.id
	LIMIT ? OFFSET ?`

// postgresMusicVector matches idx_music_tracks_search_vector (066_music_search)
// verbatim so the planner uses the GIN index.
const postgresMusicVector = `(
    setweight(to_tsvector('music_search'::regconfig, t.title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, t.artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, t.album_artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, t.album), 'C') ||
    setweight(to_tsvector('music_search'::regconfig, t.genre), 'D')
)`

// musicSearchColumns is the allowlist of columns a user may target with
// column:value syntax in a music search query.
var musicSearchColumns = map[string]string{
	"title":        "t.title",
	"artist":       "t.artist",
	"album_artist": "t.album_artist",
	"album":        "t.album",
	"genre":        "t.genre",
}

// musicColumnFilterPattern matches column:value or column:"quoted value"
// filters for music_tracks_fts columns.
var (
	musicColumnFilterPattern = regexp.MustCompile(`(?i)\b(title|artist|album_artist|album|genre)\s*:\s*(?:"([^"]*)"|([^\s()]+))`)
	danglingBoolEdges        = regexp.MustCompile(`(?i)^(?:\s*(?:AND|OR)\b\s*)+|(?:\s*\b(?:AND|OR)\s*)+$`)
)

type musicColumnFilter struct {
	column string
	value  string
}

// buildPostgresMusicQuery constructs the PostgreSQL music search statement and
// positional arguments for raw. It returns ok=false when raw has no searchable
// text.
func buildPostgresMusicQuery(raw string, limit, offset int) (string, []any, bool) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return "", nil, false
	}

	var filters []musicColumnFilter
	remaining := trimmed
	if usesFTS5Syntax(trimmed) {
		matches := musicColumnFilterPattern.FindAllStringSubmatch(trimmed, -1)
		for _, m := range matches {
			col, ok := musicSearchColumns[strings.ToLower(m[1])]
			if !ok {
				continue
			}
			val := strings.TrimSpace(m[2])
			if val == "" {
				val = strings.TrimSpace(m[3])
			}
			if val != "" {
				filters = append(filters, musicColumnFilter{column: col, value: val})
			}
		}
		if len(filters) > 0 {
			remaining = strings.TrimSpace(musicColumnFilterPattern.ReplaceAllString(trimmed, " "))
			remaining = strings.TrimSpace(danglingBoolEdges.ReplaceAllString(remaining, ""))
		}
	}

	var args []any
	var queryParts []string
	if remaining != "" {
		function, text := postgresTSQuery(remaining)
		if text != "" {
			args = append(args, text)
			queryParts = append(queryParts, fmt.Sprintf("%s('music_search'::regconfig, $%d)", function, len(args)))
		}
	}
	for _, f := range filters {
		args = append(args, f.value)
		queryParts = append(queryParts, fmt.Sprintf("phraseto_tsquery('music_search'::regconfig, $%d)", len(args)))
	}
	if len(queryParts) == 0 {
		return "", nil, false
	}

	var extraWhere strings.Builder
	for _, f := range filters {
		args = append(args, f.value)
		fmt.Fprintf(&extraWhere, "\n\t  AND to_tsvector('music_search'::regconfig, %s) @@ phraseto_tsquery('music_search'::regconfig, $%d)", f.column, len(args))
	}

	args = append(args, limit, offset)
	limitParam := len(args) - 1
	offsetParam := len(args)

	tsQueryExpr := strings.Join(queryParts, " && ")
	query := fmt.Sprintf(`
	SELECT
	    t.id, t.serial, t.rel_path, t.size, t.mtime, t.scanner_version,
	    t.title, t.artist, t.album_artist, t.album, t.album_key, t.genre,
	    t.track_no, t.disc_no, t.year, t.duration_ms, t.duration_exact,
	    t.cover_source, t.cover_key,
	    ts_headline('music_search'::regconfig,
	        concat_ws(' · ',
	            NULLIF(t.title, ''),
	            NULLIF(t.artist, ''),
	            NULLIF(t.album_artist, ''),
	            NULLIF(t.album, ''),
	            NULLIF(t.genre, '')
	        ),
	        hit.q,
	        'StartSel=<b>, StopSel=</b>, MaxWords=12, MinWords=4, MaxFragments=1'
	    ) AS snippet
	FROM (
	    SELECT t.id, ts_rank(%s, q, 1) AS rank, q
	    FROM music_tracks t, (SELECT %s AS q) sq
	    WHERE %s @@ q%s
	    ORDER BY rank DESC, t.id
	    LIMIT $%d OFFSET $%d
	) hit
	JOIN music_tracks t ON t.id = hit.id
	ORDER BY hit.rank DESC, hit.id`,
		postgresMusicVector, tsQueryExpr, postgresMusicVector, extraWhere.String(), limitParam, offsetParam)

	return query, args, true
}
