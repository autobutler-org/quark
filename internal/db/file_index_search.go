package db

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
	"unicode/utf8"
)

// SearchIndexedFiles returns the next page of files in the filename index
// (046_file_index) on one device whose lowered name holds params.Query, which
// the caller lowers with strings.ToLower. The page is in (dir, name) order
// after (AfterDir, AfterName), so a caller pages by passing the last row back.
//
// A query of three or more characters uses the pg_trgm GIN index
// (067_file_index_trgm). A shorter query has no trigram to look up, so it
// reads the rows in order through the generated ListIndexedFilesPage.
func SearchIndexedFiles(ctx context.Context, sqlDB *sql.DB, params ListIndexedFilesPageParams) ([]ListIndexedFilesPageRow, error) {
	if utf8.RuneCountInString(params.Query) < 3 {
		return NewQueries(sqlDB).ListIndexedFilesPage(ctx, params)
	}
	rows, err := sqlDB.QueryContext(ctx, postgresIndexedFileSearch,
		params.Serial, "%"+escapeLike(params.Query)+"%",
		params.AfterDir, params.AfterName, params.Limit)
	if err != nil {
		return nil, fmt.Errorf("filename search: %w", err)
	}
	defer func() { _ = rows.Close() }()
	out := []ListIndexedFilesPageRow{}
	for rows.Next() {
		var r ListIndexedFilesPageRow
		if err := rows.Scan(&r.Dir, &r.Name, &r.Size, &r.ModTime); err != nil {
			return nil, fmt.Errorf("scan filename search result: %w", err)
		}
		out = append(out, r)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("filename search: %w", err)
	}
	return out, nil
}

// likeEscaper escapes PostgreSQL LIKE wildcards so search text is matched
// literally. PostgreSQL uses '\' as LIKE's default escape character.
var likeEscaper = strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`)

func escapeLike(s string) string {
	return likeEscaper.Replace(s)
}

// postgresIndexedFileSearch is ListIndexedFilesPage backed by the pg_trgm GIN
// index from 067_file_index_trgm. Plain LIKE compiles directly to the ~~
// operator indexed by gin_trgm_ops while using '\' as its default escape.
//
// It is raw SQL rather than a sqlc query because it was written while every
// query in sql/queries also had to pass sqlc's SQLite parser, which takes no
// LIKE ... ESCAPE; that is why ListIndexedFilesPage matches with instr, which
// no trigram index serves. sqlc is PostgreSQL-only now, so nothing stops this
// statement moving to sql/queries/file_index.sql.
const postgresIndexedFileSearch = `
	SELECT f.dir, f.name, f.size, f.mod_time
	FROM file_index f
	WHERE f.serial = $1
	  AND f.is_dir = FALSE
	  AND f.search_name LIKE $2
	  AND f.dir >= $3
	  AND (f.dir > $3 OR f.name > $4)
	ORDER BY f.dir, f.name
	LIMIT $5`
