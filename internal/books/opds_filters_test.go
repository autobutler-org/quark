package books

import (
	"context"
	"slices"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

func TestListLibrary_ExactFiltersSeriesSortAndExcludeAudiobooks(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	database := dbtest.NewDB(t)
	storage := testkit.NewTempStorage(t)
	alice := testkit.CreateUser(t, database, "alice")
	bob := testkit.CreateUser(t, database, "bob")

	insert := func(relPath, format, title, sortTitle string, authors []string, series string, seriesIdx float64) {
		t.Helper()
		authorSort := ""
		if len(authors) > 0 {
			authorSort = authors[0]
		}
		if err := database.Queries.UpsertBook(ctx, db.UpsertBookParams{
			DeviceSerial:   "",
			RelPath:        relPath,
			Format:         format,
			Title:          title,
			SortTitle:      sortTitle,
			Authors:        jsonList(authors),
			AuthorSort:     authorSort,
			Series:         series,
			SeriesIndex:    seriesIdx,
			Identifiers:    "[]",
			ScannerVersion: ScannerVersion,
		}); err != nil {
			t.Fatalf("UpsertBook(%s): %v", relPath, err)
		}
	}

	insert("users/alice/dune-3.epub", "epub", "Children of Dune", "Children of Dune", []string{"Frank Herbert"}, "Dune", 3)
	insert("users/alice/dune-1.epub", "epub", "Dune", "Dune", []string{"Frank Herbert"}, "Dune", 1)
	insert("users/alice/dune-15.epub", "epub", "Dune Interlude", "Dune Interlude", []string{"Frank Herbert"}, "Dune", 1.5)
	insert("users/alice/dune-unnumbered.epub", "epub", "Dune Companion", "Dune Companion", []string{"Frank Herbert"}, "Dune", 0)
	insert("users/alice/herbert-jr.epub", "epub", "Sandworms", "Sandworms", []string{"Frank Herbert Jr."}, "Dune Expanded", 1)
	insert("users/alice/kindle.azw3", "azw3", "Kindle Book", "Kindle Book", []string{"Frank Herbert"}, "", 0)
	insert("users/alice/audio.m4b", "audiobook", "Dune Audio", "Dune Audio", []string{"Audio Narrator"}, "Audio Series", 1)
	insert("users/bob/bob-dune.epub", "epub", "Bob Private Book", "Bob Private Book", []string{"Frank Herbert"}, "Dune", 2)

	testkit.GrantPathAccess(t, database, alice.ID, "users/alice", accessutil.Owner)
	testkit.GrantPathAccess(t, database, bob.ID, "users/bob", accessutil.Owner)

	aliceLoaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  database,
		Storage:   storage.Service,
		Principal: accessutil.Principal{UserID: alice.ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	aliceAccess := aliceLoaded.Access
	bobLoaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  database,
		Storage:   storage.Service,
		Principal: accessutil.Principal{UserID: bob.ID},
	})
	if err != nil {
		t.Fatal(err)
	}
	bobAccess := bobLoaded.Access
	adminLoaded, err := accessutil.Load(accessutil.LoadParams{
		Ctx:       ctx,
		Database:  database,
		Storage:   storage.Service,
		Principal: accessutil.Principal{UserID: alice.ID, IsAdmin: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	adminAccess := adminLoaded.Access

	// Exact author match excludes "Frank Herbert Jr." and excludes Bob's private book.
	res, err := ListLibrary(ctx, ListLibraryParams{
		DB:                database.Db,
		Access:            aliceAccess,
		Serials:           []string{""},
		Author:            "frank herbert",
		ExcludeAudiobooks: true,
		Sort:              SortTitle,
	})
	if err != nil {
		t.Fatal(err)
	}
	var gotTitles []string
	for _, b := range res.Books {
		gotTitles = append(gotTitles, b.Title)
	}
	wantAuthorTitles := []string{"Children of Dune", "Dune", "Dune Companion", "Dune Interlude", "Kindle Book"}
	if !slices.Equal(gotTitles, wantAuthorTitles) {
		t.Fatalf("exact author titles = %v, want %v", gotTitles, wantAuthorTitles)
	}

	// Exact series match + SortSeries orders 1, 1.5, 3, then unnumbered (0) last,
	// and paginates across 2-item pages without duplicates or drops.
	var pagedTitles []string
	cursor := ""
	for {
		page, err := ListLibrary(ctx, ListLibraryParams{
			DB:                database.Db,
			Access:            aliceAccess,
			Serials:           []string{""},
			Series:            "dune",
			ExcludeAudiobooks: true,
			Sort:              SortSeries,
			Limit:             2,
			Cursor:            cursor,
		})
		if err != nil {
			t.Fatalf("SortSeries page: %v", err)
		}
		for _, b := range page.Books {
			pagedTitles = append(pagedTitles, b.Title)
		}
		if page.NextCursor == "" {
			break
		}
		cursor = page.NextCursor
	}
	wantSeries := []string{"Dune", "Dune Interlude", "Children of Dune", "Dune Companion"}
	if !slices.Equal(pagedTitles, wantSeries) {
		t.Fatalf("series order = %v, want %v", pagedTitles, wantSeries)
	}

	// Kindle format filter matches azw3/mobi.
	kindleRes, err := ListLibrary(ctx, ListLibraryParams{
		DB:                database.Db,
		Access:            aliceAccess,
		Serials:           []string{""},
		Format:            FormatKindle,
		ExcludeAudiobooks: true,
	})
	if err != nil || len(kindleRes.Books) != 1 || kindleRes.Books[0].Title != "Kindle Book" {
		t.Fatalf("kindle filter = %+v, err = %v", kindleRes.Books, err)
	}

	// ExcludeAudiobooks hides audiobook-only authors and series for both admin and non-admin.
	for name, acc := range map[string]accessutil.Access{
		"admin": adminAccess,
		"alice": aliceAccess,
	} {
		authors, err := ListAuthors(ctx, GroupsParams{DB: database.Db, Access: acc, Serials: []string{""}, ExcludeAudiobooks: true})
		if err != nil {
			t.Fatalf("%s ListAuthors: %v", name, err)
		}
		for _, g := range authors {
			if g.Name == "Audio Narrator" {
				t.Errorf("%s ListAuthors leaked audiobook-only author", name)
			}
		}
		series, err := ListSeries(ctx, GroupsParams{DB: database.Db, Access: acc, Serials: []string{""}, ExcludeAudiobooks: true})
		if err != nil {
			t.Fatalf("%s ListSeries: %v", name, err)
		}
		for _, g := range series {
			if g.Name == "Audio Series" {
				t.Errorf("%s ListSeries leaked audiobook-only series", name)
			}
		}
	}

	// Bob sees only his own Dune book in exact series query and count.
	bobSeries, err := ListSeries(ctx, GroupsParams{DB: database.Db, Access: bobAccess, Serials: []string{""}, ExcludeAudiobooks: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(bobSeries) != 1 || bobSeries[0].Name != "Dune" || bobSeries[0].BookCount != 1 {
		t.Fatalf("bob series = %+v, want 1 book in Dune", bobSeries)
	}
}
