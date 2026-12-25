package reading

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math"
	"path"
	"slices"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/google/uuid"
)

// Annotation kinds. A note is a field on either, not a kind of its own.
const (
	KindBookmark  = "bookmark"
	KindHighlight = "highlight"
)

// AnnotationColors are the highlight colors a mark may carry; the first is
// the one a mark without a color gets.
var AnnotationColors = []string{"yellow", "green", "blue", "pink"}

// Bounds on what one account may store in one book (#4868). The excerpt and
// note are counted in characters, the locators in bytes like the reading
// place's.
const (
	MaxExcerptChars       = 1_000
	MaxNoteChars          = 10_000
	MaxAnnotationsPerBook = 10_000
)

// ErrAnnotationNotFound reports an id the caller holds no mark under.
var ErrAnnotationNotFound = errors.New("annotation not found")

// ErrAnnotationIDInUse reports an upsert whose id already names a mark of
// another account or on another book.
var ErrAnnotationIDInUse = errors.New("annotation id is already in use")

// ErrTooManyAnnotations reports a new mark on a book that already holds
// MaxAnnotationsPerBook of the caller's.
var ErrTooManyAnnotations = fmt.Errorf("a book holds at most %d marks per person", MaxAnnotationsPerBook)

// Annotation is one account's bookmark or highlight in a book, with its note.
type Annotation struct {
	// ID is the UUID the client made for the mark.
	ID string `json:"id"`
	// DeviceSerial is the drive the book is on, empty for the internal drive.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the book's files-relative path.
	RelPath string `json:"relPath"`
	// Kind is "bookmark" or "highlight".
	Kind string `json:"kind"`
	// StartLocator and EndLocator are the reader's own spelling of where the
	// mark starts and ends; a bookmark has no end.
	StartLocator string `json:"startLocator"`
	EndLocator   string `json:"endLocator"`
	// Progress is where the mark starts, 0 to 1. A book's marks are listed in
	// its order.
	Progress float64 `json:"progress"`
	// Excerpt is the marked text, at most 1,000 characters.
	Excerpt string `json:"excerpt"`
	// Note is the reader's note on the mark, at most 10,000 characters.
	Note string `json:"note"`
	// Color is one of yellow, green, blue and pink.
	Color string `json:"color"`
	// CreatedAt and UpdatedAt are RFC 3339 in UTC.
	CreatedAt string `json:"createdAt"`
	UpdatedAt string `json:"updatedAt"`
}

// ListAnnotationsParams names the account and the book whose marks to list.
type ListAnnotationsParams struct {
	Queries      db.Querier
	UserID       int64
	DeviceSerial string
	RelPath      string
}

// ListAnnotationsResult is the account's marks in the book, in reading order.
type ListAnnotationsResult struct {
	Annotations []Annotation
}

// MarkedBook is one book an account has marked, with how many marks of each
// sort it holds (#5454).
type MarkedBook struct {
	// DeviceSerial is the drive the book is on, empty for the internal drive.
	DeviceSerial string `json:"deviceSerial"`
	// RelPath is the book's files-relative path.
	RelPath string `json:"relPath"`
	// Name is the last element of RelPath.
	Name string `json:"name"`
	// Title is the book's title in the library, empty when it has none there.
	Title string `json:"title"`
	// Bookmarks and Highlights count the account's marks of each kind.
	Bookmarks  int64 `json:"bookmarks"`
	Highlights int64 `json:"highlights"`
	// Notes counts the marks that carry a note, of either kind.
	Notes int64 `json:"notes"`
	// LastMarkedAt is when a mark in the book was last made or changed, RFC
	// 3339 in UTC.
	LastMarkedAt string `json:"lastMarkedAt"`
}

// MaxMarkedBooks is the most books ListMarkedBooks returns, and markedScan
// how many stored books it reads to find them: books whose file is gone or
// unreadable are skipped, and the scan stops there.
const (
	MaxMarkedBooks = 200
	markedScan     = 500
)

// ListMarkedBooksParams names the account whose marked books to list.
type ListMarkedBooksParams struct {
	Queries db.Querier
	UserID  int64
	// Keep reports whether a book is still there for the account to read.
	Keep func(deviceSerial, relPath string) (bool, error)
}

// UpsertAnnotationParams is a mark to create, or to replace when the account
// already holds one under ID on the same book.
type UpsertAnnotationParams struct {
	Queries      db.Querier
	UserID       int64
	ID           string
	DeviceSerial string
	RelPath      string
	Kind         string
	StartLocator string
	EndLocator   string
	Progress     float64
	Excerpt      string
	Note         string
	// Color empty is yellow.
	Color string
}

// UpsertAnnotationResult is the mark as stored.
type UpsertAnnotationResult struct {
	Annotation Annotation
}

// ListAnnotations returns an account's marks in a book, in reading order.
func ListAnnotations(ctx context.Context, params ListAnnotationsParams) (ListAnnotationsResult, error) {
	rows, err := params.Queries.ListBookAnnotations(ctx, db.ListBookAnnotationsParams{
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      accessutil.Canonical(params.RelPath),
	})
	if err != nil {
		return ListAnnotationsResult{}, err
	}
	annotations := make([]Annotation, 0, len(rows))
	for _, row := range rows {
		annotations = append(annotations, annotationFromRow(row))
	}
	return ListAnnotationsResult{Annotations: annotations}, nil
}

// ListMarkedBooks returns the books an account has marked, the one marked
// most recently first, each with its counts. A book Keep refuses is left out.
func ListMarkedBooks(ctx context.Context, params ListMarkedBooksParams) ([]MarkedBook, error) {
	rows, err := params.Queries.ListMarkedBooks(ctx, db.ListMarkedBooksParams{UserID: params.UserID, Limit: markedScan})
	if err != nil {
		return nil, err
	}
	books := []MarkedBook{}
	for _, row := range rows {
		if len(books) == MaxMarkedBooks {
			break
		}
		ok, err := params.Keep(row.DeviceSerial, row.RelPath)
		if err != nil {
			return nil, err
		}
		if ok {
			books = append(books, MarkedBook{
				DeviceSerial: row.DeviceSerial,
				RelPath:      row.RelPath,
				Name:         path.Base(row.RelPath),
				Title:        row.Title,
				Bookmarks:    row.Bookmarks,
				Highlights:   row.Highlights,
				Notes:        row.Notes,
				LastMarkedAt: formatTime(row.LastMarkedAt),
			})
		}
	}
	return books, nil
}

// UpsertAnnotation stores a mark under the id the client made. A malformed
// field is ErrInvalid; an id another account holds, or that names a mark on
// another book, is ErrAnnotationIDInUse; a new mark on a book already holding
// MaxAnnotationsPerBook of the account's is ErrTooManyAnnotations.
func UpsertAnnotation(ctx context.Context, params UpsertAnnotationParams) (UpsertAnnotationResult, error) {
	id, err := annotationID(params.ID)
	if err != nil {
		return UpsertAnnotationResult{}, err
	}
	color := params.Color
	if color == "" {
		color = AnnotationColors[0]
	}
	if err := checkAnnotation(params, color); err != nil {
		return UpsertAnnotationResult{}, err
	}
	relPath := accessutil.Canonical(params.RelPath)

	owner, err := params.Queries.GetBookAnnotationOwner(ctx, id)
	switch {
	case errors.Is(err, sql.ErrNoRows):
		count, err := params.Queries.CountBookAnnotations(ctx, db.CountBookAnnotationsParams{
			UserID: params.UserID, DeviceSerial: params.DeviceSerial, RelPath: relPath,
		})
		if err != nil {
			return UpsertAnnotationResult{}, err
		}
		if count >= MaxAnnotationsPerBook {
			return UpsertAnnotationResult{}, ErrTooManyAnnotations
		}
	case err != nil:
		return UpsertAnnotationResult{}, err
	case owner.UserID != params.UserID || owner.DeviceSerial != params.DeviceSerial || owner.RelPath != relPath:
		return UpsertAnnotationResult{}, ErrAnnotationIDInUse
	}

	// The upsert repeats the ownership check, so a mark another account
	// stored under the id since the lookup is left alone.
	row, err := params.Queries.UpsertBookAnnotation(ctx, db.UpsertBookAnnotationParams{
		ID:           id,
		UserID:       params.UserID,
		DeviceSerial: params.DeviceSerial,
		RelPath:      relPath,
		Kind:         params.Kind,
		StartLocator: params.StartLocator,
		EndLocator:   params.EndLocator,
		Progress:     params.Progress,
		Excerpt:      params.Excerpt,
		Note:         params.Note,
		Color:        color,
		Now:          now(),
	})
	if errors.Is(err, sql.ErrNoRows) {
		return UpsertAnnotationResult{}, ErrAnnotationIDInUse
	}
	if err != nil {
		return UpsertAnnotationResult{}, err
	}
	return UpsertAnnotationResult{Annotation: annotationFromRow(row)}, nil
}

// DeleteAnnotation removes one of an account's marks. An id the account holds
// no mark under, another account's included, is ErrAnnotationNotFound.
func DeleteAnnotation(ctx context.Context, queries db.Querier, userID int64, id string) error {
	id, err := annotationID(id)
	if err != nil {
		return ErrAnnotationNotFound
	}
	deleted, err := queries.DeleteBookAnnotation(ctx, db.DeleteBookAnnotationParams{ID: id, UserID: userID})
	if err != nil {
		return err
	}
	if deleted == 0 {
		return ErrAnnotationNotFound
	}
	return nil
}

// annotationID parses a client's UUID into the one spelling stored, so the
// same id in upper case or braces names the same mark.
func annotationID(raw string) (string, error) {
	id, err := uuid.Parse(raw)
	if err != nil {
		return "", fmt.Errorf("%w: id must be a UUID", ErrInvalid)
	}
	return id.String(), nil
}

func checkAnnotation(params UpsertAnnotationParams, color string) error {
	switch {
	case params.Kind != KindBookmark && params.Kind != KindHighlight:
		return fmt.Errorf("%w: kind must be %q or %q", ErrInvalid, KindBookmark, KindHighlight)
	case params.StartLocator == "":
		return fmt.Errorf("%w: startLocator is required", ErrInvalid)
	case params.Kind == KindHighlight && params.EndLocator == "":
		return fmt.Errorf("%w: a highlight needs an endLocator", ErrInvalid)
	case len(params.StartLocator) > MaxLocatorBytes || len(params.EndLocator) > MaxLocatorBytes:
		return fmt.Errorf("%w: a locator is over %d bytes", ErrInvalid, MaxLocatorBytes)
	case math.IsNaN(params.Progress) || params.Progress < 0 || params.Progress > 1:
		return fmt.Errorf("%w: progress must be between 0 and 1", ErrInvalid)
	case utf8.RuneCountInString(params.Excerpt) > MaxExcerptChars:
		return fmt.Errorf("%w: excerpt is over %d characters", ErrInvalid, MaxExcerptChars)
	case utf8.RuneCountInString(params.Note) > MaxNoteChars:
		return fmt.Errorf("%w: note is over %d characters", ErrInvalid, MaxNoteChars)
	case !slices.Contains(AnnotationColors, color):
		return fmt.Errorf("%w: color must be one of %v", ErrInvalid, AnnotationColors)
	}
	return nil
}

func annotationFromRow(row db.BookAnnotation) Annotation {
	return Annotation{
		ID:           row.ID,
		DeviceSerial: row.DeviceSerial,
		RelPath:      row.RelPath,
		Kind:         row.Kind,
		StartLocator: row.StartLocator,
		EndLocator:   row.EndLocator,
		Progress:     row.Progress,
		Excerpt:      row.Excerpt,
		Note:         row.Note,
		Color:        row.Color,
		CreatedAt:    formatTime(row.CreatedAt),
		UpdatedAt:    formatTime(row.UpdatedAt),
	}
}
