package books_test

// cspell:ignore Atuan Earthsea

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

func TestGetBookDetails(t *testing.T) {
	t.Parallel()
	l := newLibrary(t)
	seed(t, l)
	ctx := context.Background()
	if err := l.database.Queries.UpsertBook(ctx, db.UpsertBookParams{
		RelPath: "earthsea/tombs.epub", Format: "epub", Title: "The Tombs of Atuan", Authors: `[]`, Identifiers: "[]",
		Language: "en", Publisher: "Atheneum", Published: "1971", Description: "One.\n\nTwo.",
	}); err != nil {
		t.Fatal(err)
	}
	user, err := l.database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "reader", PasswordHash: "h", RecoveryPhraseHash: "r"})
	if err != nil {
		t.Fatal(err)
	}
	finished := time.Date(2026, 12, 2, 9, 0, 0, 0, time.UTC)
	if _, err := l.database.Queries.SaveReadingPlace(ctx, db.SaveReadingPlaceParams{
		UserID: user.ID, RelPath: "earthsea/tombs.epub", Progress: 1, Finished: true, Now: finished,
	}); err != nil {
		t.Fatal(err)
	}
	l.principal = accessutil.Principal{UserID: user.ID, IsAdmin: true}

	var got books.BookDetailsJSON
	l.get("/api/v1/books/details?path=earthsea/tombs.epub", &got)
	want := books.BookDetailsJSON{
		Language: "en", Publisher: "Atheneum", Published: "1971", Description: "One.\n\nTwo.",
		StartedAt: finished.Format(time.RFC3339), FinishedAt: finished.Format(time.RFC3339),
		CanEdit: true,
	}
	if got != want {
		t.Errorf("details = %+v, want %+v", got, want)
	}

	// A book the reader has not opened has no times, and another account
	// sees none of this one's.
	l.principal = accessutil.System
	got = books.BookDetailsJSON{}
	l.get("/api/v1/books/details?path=earthsea/tombs.epub", &got)
	if got.StartedAt != "" || got.FinishedAt != "" || got.Publisher != "Atheneum" {
		t.Errorf("another account's details = %+v", got)
	}

	for path, code := range map[string]int{
		"/api/v1/books/details":                     http.StatusBadRequest,
		"/api/v1/books/details?path=missing.epub":   http.StatusNotFound,
		"/api/v1/books/details?path=x&serial=gone1": http.StatusNotFound,
	} {
		if w := doGet(l.engine, path); w.Code != code {
			t.Errorf("%s = %d %s, want %d", path, w.Code, w.Body.String(), code)
		}
	}
}
