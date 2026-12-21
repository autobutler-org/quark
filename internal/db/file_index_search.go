package db

import (
	"context"
	"database/sql"
	"strings"
	"unicode/utf8"
)

// SearchIndexedFiles returns the next page of files in the filename index
// (046_file_index) on one device whose lowered name holds params.Query, which
// the caller lowers with strings.ToLower. The page is in (dir, name) order
// after (AfterDir, AfterName), so a caller pages by passing the last row back.
//
// A query of three or more characters uses the pg_trgm GIN index through
// SearchIndexedFilesPage. A shorter query has no trigram to look up, so it
// reads the rows in order through ListIndexedFilesPage.
func SearchIndexedFiles(ctx context.Context, sqlDB *sql.DB, params ListIndexedFilesPageParams) ([]ListIndexedFilesPageRow, error) {
	queries := NewQueries(sqlDB)
	if utf8.RuneCountInString(params.Query) < 3 {
		return queries.ListIndexedFilesPage(ctx, params)
	}
	rows, err := queries.SearchIndexedFilesPage(ctx, SearchIndexedFilesPageParams{
		Serial:    params.Serial,
		Pattern:   "%" + likeEscaper.Replace(params.Query) + "%",
		AfterDir:  params.AfterDir,
		AfterName: params.AfterName,
		Limit:     params.Limit,
	})
	if err != nil {
		return nil, err
	}
	out := make([]ListIndexedFilesPageRow, 0, len(rows))
	for _, r := range rows {
		out = append(out, ListIndexedFilesPageRow(r))
	}
	return out, nil
}

// likeEscaper escapes PostgreSQL LIKE wildcards so search text is matched
// literally. PostgreSQL uses '\' as LIKE's default escape character.
var likeEscaper = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)
