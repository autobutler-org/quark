package musicutil

import (
	"context"
	"database/sql"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/searchutil"
)

func search(params SearchParams) (SearchResultPage, error) {
	limit := clampLimit(params.Limit)
	if params.Access.Principal().IsAdmin {
		results, err := searchPage(params.Ctx, params.DB, params.Query, limit, 0)
		return SearchResultPage{Results: results}, err
	}
	page, err := searchutil.ReadablePage(searchutil.ReadablePageParams[SearchResult]{
		Limit: limit,
		Fetch: func(limit, offset int) ([]SearchResult, error) {
			return searchPage(params.Ctx, params.DB, params.Query, limit, offset)
		},
		Readable: func(r SearchResult) bool {
			return params.Access.Check(r.Track.Serial, r.Track.RelPath, accessutil.Read).Readable
		},
	})
	return SearchResultPage(page), err
}

// searchPage returns up to limit matches ranked after the first offset.
func searchPage(ctx context.Context, sqlDB *sql.DB, query string, limit, offset int) ([]SearchResult, error) {
	matches, err := db.SearchMusicTracks(ctx, sqlDB, db.SearchMusicParams{
		Query:  query,
		Limit:  limit,
		Offset: offset,
	})
	if err != nil {
		return nil, err
	}
	results := make([]SearchResult, len(matches))
	for i, m := range matches {
		results[i] = SearchResult{Track: trackFromRow(m.Track), Snippet: m.Snippet}
	}
	return results, nil
}
