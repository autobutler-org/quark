package db

import (
	"context"
	"database/sql"
	"fmt"
	"regexp"
	"strings"
)

// ContentMatch is one content search hit.
type ContentMatch struct {
	// Serial is the storage device serial that holds the file.
	Serial string
	// RelPath is the file's path within the device's files directory.
	RelPath string
	// Snippet is an excerpt of the file's text with the matched terms wrapped
	// in <b>…</b>.
	Snippet string
}

// SearchContentParams is one page of a content search.
type SearchContentParams struct {
	// Query is the search text as the user typed it. Plain text is searched
	// as one phrase; FTS5-style syntax (quotes, AND, OR, NOT, NEAR, prefix
	// stars, column filters) is translated for PostgreSQL websearch_to_tsquery.
	Query string
	// Limit and Offset pick the page out of the ranked matches. The caller
	// bounds Limit.
	Limit  int
	Offset int
}

// SearchContent runs a full-text search over file_content using PostgreSQL's
// tsvector column and GIN index (041_content_search), ranked with ts_rank and
// excerpted with ts_headline, and returns up to Limit matches after Offset.
func SearchContent(ctx context.Context, sqlDB *sql.DB, params SearchContentParams) ([]ContentMatch, error) {
	function, text := postgresTSQuery(params.Query)
	rows, err := sqlDB.QueryContext(ctx, fmt.Sprintf(postgresContentSearch, function), text, params.Limit, params.Offset)
	if err != nil {
		return nil, fmt.Errorf("content search: %w", err)
	}
	defer func() { _ = rows.Close() }()

	matches := []ContentMatch{}
	for rows.Next() {
		var m ContentMatch
		if err := rows.Scan(&m.Serial, &m.RelPath, &m.Snippet); err != nil {
			return nil, fmt.Errorf("scan content search result: %w", err)
		}
		matches = append(matches, m)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("content search: %w", err)
	}
	return matches, nil
}

// FTS5Query normalizes user search text: plain text without boolean/quote
// syntax becomes a quoted phrase; balanced FTS-style syntax passes through.
// Empty text returns `""`.
func FTS5Query(q string) string {
	q = strings.TrimSpace(q)
	if q == "" {
		return `""`
	}
	if usesFTS5Syntax(q) {
		return q
	}
	return `"` + strings.ReplaceAll(q, `"`, `""`) + `"`
}

// postgresContentSearch is SearchContent's statement on PostgreSQL, with the
// tsquery function postgresTSQuery picks in place of %s.
//
// The page is ranked and cut in the inner query and only then excerpted:
// ts_headline re-reads a file's whole text, so it runs for the rows returned
// and not for every match. ts_rank's normalization 1 divides by the log of
// the text's length.
const postgresContentSearch = `
	SELECT
	    fc.serial,
	    fc.rel_path,
	    ts_headline('english', fc.extracted, hit.q,
	        'StartSel=<b>, StopSel=</b>, MaxWords=20, MinWords=10, MaxFragments=1') AS snippet
	FROM (
	    SELECT fc.id, ts_rank(fc.search_vector, q, 1) AS rank, q
	    FROM file_content fc, %s('english', $1) AS q
	    WHERE fc.search_vector @@ q
	    ORDER BY rank DESC, fc.id
	    LIMIT $2 OFFSET $3
	) hit
	JOIN file_content fc ON fc.id = hit.id
	ORDER BY hit.rank DESC, hit.id`

// usesFTS5Syntax reports whether q uses search query syntax (quotes, boolean
// operators, column filters, parentheses) with balanced quotes and parens.
func usesFTS5Syntax(q string) bool {
	upper := strings.ToUpper(q)
	balanced := strings.Count(q, `"`)%2 == 0 && strings.Count(q, "(") == strings.Count(q, ")")
	return balanced && (strings.ContainsAny(q, `"*:()`) ||
		strings.Contains(upper, " AND ") ||
		strings.Contains(upper, " OR ") ||
		strings.Contains(upper, " NOT ") ||
		strings.Contains(upper, "NEAR("))
}

// The FTS-style syntax postgresTSQuery rewrites for websearch_to_tsquery.
var (
	fts5ColumnFilter = regexp.MustCompile(`\{[^}]*\}\s*:|\b\w+\s*:`)
	fts5NearDistance = regexp.MustCompile(`,\s*\d+\s*\)`)
	fts5Near         = regexp.MustCompile(`\bNEAR\b`)
	fts5And          = regexp.MustCompile(`\bAND\b`)
	fts5Not          = regexp.MustCompile(`\bNOT\s+`)
)

// postgresTSQuery turns search text into a PostgreSQL tsquery function and
// argument. Plain text becomes phraseto_tsquery; search syntax goes to
// websearch_to_tsquery.
func postgresTSQuery(q string) (function, text string) {
	q = strings.TrimSpace(q)
	if !usesFTS5Syntax(q) {
		return "phraseto_tsquery", q
	}
	q = fts5ColumnFilter.ReplaceAllString(q, " ")
	q = fts5NearDistance.ReplaceAllString(q, ")")
	q = fts5Near.ReplaceAllString(q, " ")
	q = fts5And.ReplaceAllString(q, " ")
	q = fts5Not.ReplaceAllString(q, "-")
	return "websearch_to_tsquery", strings.ReplaceAll(q, "*", "")
}
