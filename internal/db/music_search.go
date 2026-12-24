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
	// one phrase; quotes, column filters, AND, OR, NOT are translated for
	// PostgreSQL full-text search.
	Query  string
	Limit  int
	Offset int
}

// SearchMusicTracks runs a full-text search over music_tracks using the
// music_search text search configuration and GIN index from 066_music_search,
// ranked with ts_rank and excerpted with ts_headline.
func SearchMusicTracks(ctx context.Context, sqlDB *sql.DB, params SearchMusicParams) ([]MusicMatch, error) {
	query, args, ok := buildPostgresMusicQuery(params.Query, params.Limit, params.Offset)
	if !ok {
		return []MusicMatch{}, nil
	}
	rows, err := sqlDB.QueryContext(ctx, query, args...)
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
			&t.Composer, &t.ComposerSort, &t.WorkTitle, &t.WorkKey, &t.WorkSource,
			&t.Grouping, &t.MbWorkID, &t.CatalogNo, &t.MovementName, &t.MovementNo,
			&t.MovementTotal, &t.RecordingKey, &t.Conductor, &t.Ensemble, &t.Soloist,
			&t.AddedAt,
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

// postgresMusicVector matches idx_music_tracks_search_vector (118_classical_music)
// verbatim so the planner uses the GIN index.
const postgresMusicVector = `(
    setweight(to_tsvector('music_search'::regconfig, t.title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, t.work_title), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, t.movement_name), 'A') ||
    setweight(to_tsvector('music_search'::regconfig, t.composer), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, t.artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, t.album_artist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, t.conductor), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, t.ensemble), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, t.soloist), 'B') ||
    setweight(to_tsvector('music_search'::regconfig, t.album), 'C') ||
    setweight(to_tsvector('music_search'::regconfig, t.catalog_no), 'C') ||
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
	"composer":     "t.composer",
	"work":         "t.work_title",
	"conductor":    "t.conductor",
	"ensemble":     "t.ensemble",
	"soloist":      "t.soloist",
	"catalog":      "t.catalog_no",
}

// musicColumnFilterPattern matches column:value or column:"quoted value"
// filters for music track metadata columns.
var (
	musicColumnFilterPattern = regexp.MustCompile(`(?i)\b(title|artist|album_artist|album|genre|composer|work|conductor|ensemble|soloist|catalog)\s*:\s*(?:"([^"]*)"|([^\s()]+))`)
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
	    t.composer, t.composer_sort, t.work_title, t.work_key, t.work_source,
	    t.grouping, t.mb_work_id, t.catalog_no, t.movement_name, t.movement_no,
	    t.movement_total, t.recording_key, t.conductor, t.ensemble, t.soloist,
	    t.added_at,
	    ts_headline('music_search'::regconfig,
	        concat_ws(' · ',
	            NULLIF(t.title, ''),
	            NULLIF(t.work_title, ''),
	            NULLIF(t.movement_name, ''),
	            NULLIF(t.composer, ''),
	            NULLIF(t.artist, ''),
	            NULLIF(t.album_artist, ''),
	            NULLIF(t.conductor, ''),
	            NULLIF(t.ensemble, ''),
	            NULLIF(t.soloist, ''),
	            NULLIF(t.album, ''),
	            NULLIF(t.catalog_no, ''),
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
