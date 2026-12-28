package db

import (
	"reflect"
	"strings"
	"testing"
)

func TestBuildPostgresMusicQuery(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name         string
		raw          string
		limit        int
		offset       int
		wantEmpty    bool
		wantContains []string
		wantArgs     []any
	}{
		{
			name:      "empty query",
			raw:       "   ",
			limit:     10,
			offset:    0,
			wantEmpty: true,
		},
		{
			name:         "plain phrase",
			raw:          "cafe song",
			limit:        20,
			offset:       5,
			wantContains: []string{"phraseto_tsquery('music_search'::regconfig, $1)", "LIMIT $2 OFFSET $3"},
			wantArgs:     []any{"cafe song", 20, 5},
		},
		{
			name:         "unbalanced quote falls back to phrase",
			raw:          `odd "quote`,
			limit:        10,
			offset:       0,
			wantContains: []string{"phraseto_tsquery('music_search'::regconfig, $1)", "LIMIT $2 OFFSET $3"},
			wantArgs:     []any{`odd "quote`, 10, 0},
		},
		{
			name:         "boolean OR query",
			raw:          "jazz OR rock",
			limit:        10,
			offset:       0,
			wantContains: []string{"websearch_to_tsquery('music_search'::regconfig, $1)", "LIMIT $2 OFFSET $3"},
			wantArgs:     []any{"jazz OR rock", 10, 0},
		},
		{
			name:   "column filter only",
			raw:    "genre:jazz",
			limit:  10,
			offset: 0,
			wantContains: []string{
				"phraseto_tsquery('music_search'::regconfig, $1)",
				"to_tsvector('music_search'::regconfig, t.genre) @@ phraseto_tsquery('music_search'::regconfig, $2)",
				"LIMIT $3 OFFSET $4",
			},
			wantArgs: []any{"jazz", "jazz", 10, 0},
		},
		{
			name:   "spaced column filter",
			raw:    "artist : nina",
			limit:  10,
			offset: 0,
			wantContains: []string{
				"to_tsvector('music_search'::regconfig, t.artist) @@ phraseto_tsquery('music_search'::regconfig, $2)",
			},
			wantArgs: []any{"nina", "nina", 10, 0},
		},
		{
			name:   "quoted column filter with free text",
			raw:    `artist:"Nina Simone" blue`,
			limit:  15,
			offset: 2,
			wantContains: []string{
				"phraseto_tsquery('music_search'::regconfig, $1)",
				"phraseto_tsquery('music_search'::regconfig, $2)",
				"to_tsvector('music_search'::regconfig, t.artist) @@ phraseto_tsquery('music_search'::regconfig, $3)",
				"LIMIT $4 OFFSET $5",
			},
			wantArgs: []any{"blue", "Nina Simone", "Nina Simone", 15, 2},
		},
		{
			name:   "multiple column filters joined with AND",
			raw:    "genre:jazz AND artist:nina",
			limit:  10,
			offset: 0,
			wantContains: []string{
				"phraseto_tsquery('music_search'::regconfig, $1) && phraseto_tsquery('music_search'::regconfig, $2)",
				"to_tsvector('music_search'::regconfig, t.genre) @@ phraseto_tsquery('music_search'::regconfig, $3)",
				"to_tsvector('music_search'::regconfig, t.artist) @@ phraseto_tsquery('music_search'::regconfig, $4)",
				"LIMIT $5 OFFSET $6",
			},
			wantArgs: []any{"jazz", "nina", "jazz", "nina", 10, 0},
		},
		{
			name:   "classical column filters",
			raw:    `composer:"Beethoven" AND catalog:op67`,
			limit:  10,
			offset: 0,
			wantContains: []string{
				"phraseto_tsquery('music_search'::regconfig, $1) && phraseto_tsquery('music_search'::regconfig, $2)",
				"to_tsvector('music_search'::regconfig, t.composer) @@ phraseto_tsquery('music_search'::regconfig, $3)",
				"to_tsvector('music_search'::regconfig, t.catalog_no) @@ phraseto_tsquery('music_search'::regconfig, $4)",
				"LIMIT $5 OFFSET $6",
			},
			wantArgs: []any{"Beethoven", "op67", "Beethoven", "op67", 10, 0},
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			query, args, ok := buildPostgresMusicQuery(tc.raw, tc.limit, tc.offset)
			if tc.wantEmpty {
				if ok {
					t.Fatalf("buildPostgresMusicQuery(%q) returned ok=true, want false", tc.raw)
				}
				return
			}
			if !ok {
				t.Fatalf("buildPostgresMusicQuery(%q) returned ok=false, want true", tc.raw)
			}
			for _, sub := range tc.wantContains {
				if !strings.Contains(query, sub) {
					t.Errorf("query missing %q:\n%s", sub, query)
				}
			}
			if !reflect.DeepEqual(args, tc.wantArgs) {
				t.Errorf("args = %#v, want %#v", args, tc.wantArgs)
			}
		})
	}
}
