package books

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"unicode"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
)

// MaxRenameBooks is the most books one rename of an author changes.
const MaxRenameBooks = 1000

// ErrTooManyBooks is a rename of an author with more than [MaxRenameBooks]
// books the caller can change.
var ErrTooManyBooks = errors.New("an author with more than 1,000 books can't be renamed")

// BookAuthors is who one book was by before a rename: what an undo puts back.
type BookAuthors struct {
	BookRef
	Authors []string
	// AuthorSort is the name the book sorted under.
	AuthorSort string
	// Corrected reports whether Authors was already a correction, rather than
	// what the book itself says.
	Corrected bool
}

// AuthorRename is what a rename, or its undo, did.
type AuthorRename struct {
	// Before is what each changed book said, in the order they were added.
	Before []BookAuthors
	// LeftAlone counts the books the caller can read but not change.
	LeftAlone int
}

// RenameAuthorParams names who is renaming, and where.
type RenameAuthorParams struct {
	DB     *sql.DB
	Access accessutil.Access
	// Serials are the drives to look on.
	Serials []string
	// From is matched without case, as the author list groups names.
	From, To string
}

// RenameAuthor corrects every book by From that the caller can write to so it
// is by To instead (#5230). A To the library already has merges the two. Each
// book keeps its other authors and their order, and names To once. It is one
// transaction, and no book file is opened. A To that cannot be stored is
// [ErrInvalidDetails].
func RenameAuthor(ctx context.Context, params RenameAuthorParams) (AuthorRename, error) {
	to := tidy(params.To)
	if err := checkAuthor(to); err != nil {
		return AuthorRename{}, err
	}
	if params.From == "" {
		return AuthorRename{}, fmt.Errorf("%w: the author to rename is required", ErrInvalidDetails)
	}
	var done AuthorRename
	err := db.InTx(ctx, params.DB, func(q db.Querier) error {
		rows, err := q.LockBooksByAuthor(ctx, db.LockBooksByAuthorParams{
			Serials: db.MarshalStringList(params.Serials), Author: params.From,
		})
		if err != nil {
			return err
		}
		for _, row := range rows {
			before := BookAuthors{BookRef: BookRef{DeviceSerial: row.DeviceSerial, RelPath: row.RelPath}, AuthorSort: row.AuthorSort}
			if err := json.Unmarshal([]byte(row.Authors), &before.Authors); err != nil {
				return fmt.Errorf("reading the authors of %s: %w", row.RelPath, err)
			}
			after := renamed(before.Authors, params.From, to)
			if slices.Equal(after, before.Authors) || !done.canWrite(params.Access, before.BookRef) {
				continue
			}
			if len(done.Before) == MaxRenameBooks {
				return ErrTooManyBooks
			}
			authorSort := before.AuthorSort
			if after[0] != before.Authors[0] {
				authorSort = sortName(after[0])
			}
			if before.Corrected, err = setAuthors(ctx, q, params.Access, before.BookRef, &after, after, authorSort); err != nil {
				return err
			}
			done.Before = append(done.Before, before)
		}
		return nil
	})
	if err != nil {
		return AuthorRename{}, err
	}
	return done, nil
}

// UndoRenameParams is what a rename answered, to put back.
type UndoRenameParams struct {
	DB     *sql.DB
	Access accessutil.Access
	Before []BookAuthors
}

// UndoRenameAuthor puts back who each book was by before [RenameAuthor], in
// one transaction. A book the caller cannot write to is left alone, and one
// that has since moved or gone is passed over.
func UndoRenameAuthor(ctx context.Context, params UndoRenameParams) (AuthorRename, error) {
	if len(params.Before) > MaxRenameBooks {
		return AuthorRename{}, ErrTooManyBooks
	}
	for _, b := range params.Before {
		if len(b.Authors) > maxAuthors {
			return AuthorRename{}, fmt.Errorf("%w: a book can have at most %d authors", ErrInvalidDetails, maxAuthors)
		}
		for _, name := range append([]string{b.AuthorSort}, b.Authors...) {
			if len(name) > maxFieldBytes || strings.ContainsRune(name, 0) {
				return AuthorRename{}, fmt.Errorf("%w: an author's name cannot be stored", ErrInvalidDetails)
			}
		}
	}
	var done AuthorRename
	err := db.InTx(ctx, params.DB, func(q db.Querier) error {
		for _, b := range params.Before {
			b.RelPath = accessutil.Canonical(b.RelPath)
			if !done.canWrite(params.Access, b.BookRef) {
				continue
			}
			var correction *[]string
			if b.Corrected {
				correction = &b.Authors
			}
			_, err := setAuthors(ctx, q, params.Access, b.BookRef, correction, b.Authors, b.AuthorSort)
			if errors.Is(err, ErrNoBook) {
				continue
			}
			if err != nil {
				return err
			}
			done.Before = append(done.Before, b)
		}
		return nil
	})
	if err != nil {
		return AuthorRename{}, err
	}
	return done, nil
}

// canWrite reports whether the caller can change the book, and counts one it
// can only read.
func (r *AuthorRename) canWrite(access accessutil.Access, book BookRef) bool {
	check := access.Check(book.DeviceSerial, book.RelPath, accessutil.Write)
	if check.Readable && !check.Allowed {
		r.LeftAlone++
	}
	return check.Readable && check.Allowed
}

// setAuthors shows a book by shown and stores correction as its corrected
// authors, nil for none, leaving its other corrections. It reports whether
// the authors were corrected before. The library row goes first, so a scan of
// the same book waits for the transaction. A book the library does not have
// is [ErrNoBook].
func setAuthors(
	ctx context.Context, q db.Querier, access accessutil.Access, book BookRef, correction *[]string, shown []string, authorSort string,
) (corrected bool, err error) {
	n, err := q.SetBookAuthors(ctx, db.SetBookAuthorsParams{
		DeviceSerial: book.DeviceSerial, RelPath: book.RelPath, Authors: jsonList(shown), AuthorSort: authorSort,
	})
	if err != nil {
		return false, err
	}
	if n == 0 {
		return false, ErrNoBook
	}
	c, err := GetCorrection(ctx, q, book.DeviceSerial, book.RelPath)
	if err != nil {
		return false, err
	}
	corrected = c.Authors != nil
	c.Authors = correction
	return corrected, putCorrection(ctx, q, book.DeviceSerial, book.RelPath, access.Principal().UserID, c)
}

// renamed is authors with from, and any other spelling of to, as to. It is
// named once, where the first of them was.
func renamed(authors []string, from, to string) []string {
	out := make([]string, 0, len(authors))
	named := false
	for _, name := range authors {
		if !strings.EqualFold(name, from) && !strings.EqualFold(name, to) {
			out = append(out, name)
		} else if !named {
			out, named = append(out, to), true
		}
	}
	return out
}

// checkAuthor holds one author's name to the bounds a book's own is held to.
func checkAuthor(name string) error {
	switch {
	case name == "":
		return fmt.Errorf("%w: an author's name is required", ErrInvalidDetails)
	case len(name) > maxFieldBytes:
		return fmt.Errorf("%w: an author's name is over %d bytes", ErrInvalidDetails, maxFieldBytes)
	case strings.ContainsFunc(name, unicode.IsControl):
		return fmt.Errorf("%w: an author's name holds a control character", ErrInvalidDetails)
	}
	return nil
}
