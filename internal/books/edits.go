package books

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"slices"
	"strings"
	"unicode"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/music"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/audiobookutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrInvalidDetails is a correction that cannot be stored: no title, or a field
// over its limit.
var ErrInvalidDetails = errors.New("invalid book details")

// Details are the fields of a book a person can correct (#5228).
type Details struct {
	Title   string
	Authors []string
	// Series is empty for a book in no series, and SeriesIndex 0 for one
	// with no number.
	Series      string
	SeriesIndex float64
}

// Correction is what a person changed about one book. A nil field was not
// corrected, so the book's own value stands.
type Correction struct {
	Title       *string
	Authors     *[]string
	Series      *string
	SeriesIndex *float64
	// Cover is the version of the cover someone chose (#5229), empty when the
	// book keeps its own.
	Cover string
}

// IsEmpty reports whether nothing is corrected.
func (c Correction) IsEmpty() bool { return c == Correction{} }

// Apply lays the correction over what the book says.
func (c Correction) Apply(d Details) Details {
	if c.Title != nil {
		d.Title = *c.Title
	}
	if c.Authors != nil {
		d.Authors = *c.Authors
	}
	if c.Series != nil {
		d.Series = *c.Series
	}
	if c.SeriesIndex != nil {
		d.SeriesIndex = *c.SeriesIndex
	}
	return d
}

// correctionBetween is the correction that turns own, what the book says,
// into want, which [cleanDetails] made. A field that matches the book, its
// own tidied the same way, is not corrected.
func correctionBetween(own, want Details) Correction {
	var c Correction
	if want.Title != tidy(own.Title) {
		c.Title = &want.Title
	}
	if !slices.Equal(want.Authors, tidyAuthors(own.Authors)) {
		c.Authors = &want.Authors
	}
	if want.Series != tidy(own.Series) {
		c.Series = &want.Series
	}
	if want.SeriesIndex != own.SeriesIndex {
		c.SeriesIndex = &want.SeriesIndex
	}
	return c
}

// GetCorrection reads the correction stored for a book, empty when it has
// none.
func GetCorrection(ctx context.Context, queries db.Querier, serial, relPath string) (Correction, error) {
	row, err := queries.GetBookEdit(ctx, db.GetBookEditParams{DeviceSerial: serial, RelPath: accessutil.Canonical(relPath)})
	if errors.Is(err, sql.ErrNoRows) {
		return Correction{}, nil
	}
	if err != nil {
		return Correction{}, err
	}
	var c Correction
	if row.Title.Valid {
		c.Title = &row.Title.String
	}
	if row.Authors.Valid {
		authors := []string{}
		if err := json.Unmarshal([]byte(row.Authors.String), &authors); err != nil {
			return Correction{}, fmt.Errorf("reading the corrected authors of %s: %w", relPath, err)
		}
		c.Authors = &authors
	}
	if row.Series.Valid {
		c.Series = &row.Series.String
	}
	c.Cover = row.CoverVersion.String
	if row.SeriesIndex.Valid {
		c.SeriesIndex = &row.SeriesIndex.Float64
	}
	return c, nil
}

// putCorrection stores c as the book's whole correction, or drops the row
// when nothing is corrected. The chosen picture itself is not in c: the caller
// has stored or cleared it.
func putCorrection(ctx context.Context, q db.Querier, serial, relPath string, userID int64, c Correction) error {
	if c.IsEmpty() {
		return q.DeleteBookEdit(ctx, db.DeleteBookEditParams{DeviceSerial: serial, RelPath: relPath})
	}
	row := db.SaveBookEditParams{
		DeviceSerial: serial,
		RelPath:      relPath,
		UpdatedBy:    sql.NullInt64{Int64: userID, Valid: userID != 0},
	}
	if c.Title != nil {
		row.Title = sql.NullString{String: *c.Title, Valid: true}
	}
	if c.Authors != nil {
		row.Authors = sql.NullString{String: jsonList(*c.Authors), Valid: true}
	}
	if c.Series != nil {
		row.Series = sql.NullString{String: *c.Series, Valid: true}
	}
	if c.SeriesIndex != nil {
		row.SeriesIndex = sql.NullFloat64{Float64: *c.SeriesIndex, Valid: true}
	}
	return q.SaveBookEdit(ctx, row)
}

// details is the part of m a person can correct.
func (m Metadata) details() Details {
	d := Details{Title: m.Title, Authors: make([]string, 0, len(m.Authors)), Series: m.Series, SeriesIndex: m.SeriesIndex}
	for _, a := range m.Authors {
		d.Authors = append(d.Authors, a.Name)
	}
	return d
}

// corrected is m with c laid over it. A corrected title or author gets its
// sort form worked out again; an author the book also names keeps the book's.
func (m Metadata) corrected(c Correction) Metadata {
	d := c.Apply(m.details())
	if c.Title != nil {
		m.Title, m.SortTitle = d.Title, sortTitle(d.Title)
	}
	if c.Authors != nil {
		own := m.Authors
		m.Authors = make([]Author, 0, len(d.Authors))
		for _, name := range d.Authors {
			author := Author{Name: name, SortName: sortName(name)}
			if i := slices.IndexFunc(own, func(a Author) bool { return a.Name == name }); i >= 0 {
				author = own[i]
			}
			m.Authors = append(m.Authors, author)
		}
	}
	m.Series, m.SeriesIndex = d.Series, d.SeriesIndex
	if c.Cover != "" {
		m.Cover = Cover{Kind: CoverChosen, Path: c.Cover}
	}
	return m
}

// BookEdit is a book's details as shown beside what the book itself says.
type BookEdit struct {
	// Current has the correction applied; Own is what the book says.
	Current, Own Details
	// Cover is the cover shown: the one someone chose, or the book's own.
	Cover Cover
}

// EditParams names one book to read or correct.
type EditParams struct {
	DB *sql.DB
	// FS is the files namespace of the drive the book is on.
	FS vfs.VFS
	// Serial is the drive, empty for the internal one.
	Serial  string
	RelPath string
}

// SaveEditParams is what a book should say.
type SaveEditParams struct {
	EditParams
	// UserID is who is correcting it, 0 for nobody in particular.
	UserID int64
	// Details are every field as it should read. A field that matches what
	// the book says is not a correction, and clears one stored before.
	Details Details
}

// GetEdit reads the book's own details from its file, and the correction laid
// over them. A path with no book the library lists is [ErrNoBook].
func GetEdit(ctx context.Context, params EditParams) (BookEdit, error) {
	_, m, err := readBook(ctx, params.FS, params.RelPath)
	if err != nil {
		return BookEdit{}, err
	}
	c, err := GetCorrection(ctx, db.NewQueries(params.DB), params.Serial, params.RelPath)
	if err != nil {
		return BookEdit{}, err
	}
	return BookEdit{Current: c.Apply(m.details()), Own: m.details(), Cover: m.corrected(c).Cover}, nil
}

// SaveEdit stores what a person says about a book and updates its
// book_library row in the same transaction, without changing the file. Only
// the fields that differ from the book's own are kept, and a chosen cover stays.
// Details that cannot be
// stored are [ErrInvalidDetails].
func SaveEdit(ctx context.Context, params SaveEditParams) (BookEdit, error) {
	want, err := cleanDetails(params.Details)
	if err != nil {
		return BookEdit{}, err
	}
	return writeEdit(ctx, params.EditParams, params.UserID, func(_ db.Querier, own Details, stored Correction) (Correction, error) {
		c := correctionBetween(own, want)
		c.Cover = stored.Cover
		return c, nil
	})
}

// DropEdit forgets every correction to a book, a chosen cover included, so it
// shows its own details again.
func DropEdit(ctx context.Context, params EditParams) (BookEdit, error) {
	return writeEdit(ctx, params, 0, func(db.Querier, Details, Correction) (Correction, error) { return Correction{}, nil })
}

// SaveCover makes jpeg, which the Quark encoded, the book's cover for everyone
// (#5229), ahead of any the book has. The file is not changed.
func SaveCover(ctx context.Context, params EditParams, userID int64, jpeg []byte) (BookEdit, error) {
	sum := sha256.Sum256(jpeg)
	return putCover(ctx, params, userID, jpeg, hex.EncodeToString(sum[:8]))
}

// DropCover forgets the cover someone chose, so the book shows its own. Its
// other corrections stay.
func DropCover(ctx context.Context, params EditParams, userID int64) (BookEdit, error) {
	return putCover(ctx, params, userID, nil, "")
}

func putCover(ctx context.Context, params EditParams, userID int64, jpeg []byte, version string) (BookEdit, error) {
	return writeEdit(ctx, params, userID, func(q db.Querier, _ Details, stored Correction) (Correction, error) {
		stored.Cover = version
		return stored, q.SaveBookEditCover(ctx, db.SaveBookEditCoverParams{
			DeviceSerial: params.Serial,
			RelPath:      accessutil.Canonical(params.RelPath),
			Cover:        jpeg,
			CoverVersion: sql.NullString{String: version, Valid: version != ""},
			UpdatedBy:    sql.NullInt64{Int64: userID, Valid: userID != 0},
		})
	})
}

// writeEdit stores the correction correct makes of what the book says and what
// was stored, and updates the book's row, in one transaction.
func writeEdit(
	ctx context.Context, params EditParams, userID int64,
	correct func(q db.Querier, own Details, stored Correction) (Correction, error),
) (BookEdit, error) {
	relPath := accessutil.Canonical(params.RelPath)
	fi, m, err := readBook(ctx, params.FS, relPath)
	if err != nil {
		return BookEdit{}, err
	}
	own := m.details()
	var c Correction
	err = db.InTx(ctx, params.DB, func(q db.Querier) error {
		return writeRow(ctx, q, params.Serial, relPath, fi, m, func() (Correction, error) {
			stored, err := GetCorrection(ctx, q, params.Serial, relPath)
			if err != nil {
				return Correction{}, err
			}
			if c, err = correct(q, own, stored); err != nil {
				return Correction{}, err
			}
			return c, putCorrection(ctx, q, params.Serial, relPath, userID, c)
		})
	})
	return BookEdit{Current: c.Apply(own), Own: own, Cover: m.corrected(c).Cover}, err
}

// readBook reads the details of the book at relPath, a file or an audiobook
// that is a folder, and what its row records about the file.
func readBook(ctx context.Context, fsys vfs.VFS, relPath string) (vfs.FileInfo, Metadata, error) {
	relPath = accessutil.Canonical(relPath)
	if outsideLibrary(relPath) {
		return vfs.FileInfo{}, Metadata{}, ErrNoBook
	}
	fi, err := fsys.Stat(ctx, relPath)
	if errors.Is(err, vfs.ErrNotFound) {
		return vfs.FileInfo{}, Metadata{}, ErrNoBook
	}
	if err != nil {
		return vfs.FileInfo{}, Metadata{}, err
	}
	if fi.IsDir {
		folder, err := audiobookutil.ClassifyFolder(ctx, fsys, relPath, func(c context.Context, fi vfs.FileInfo) string {
			return music.ReadGenre(c, fsys, fi)
		})
		if err != nil {
			return vfs.FileInfo{}, Metadata{}, err
		}
		fi.Size, fi.ModTime = folder.TotalSize, folder.LatestModTime
	} else if !IsBookPath(relPath) {
		return vfs.FileInfo{}, Metadata{}, ErrNoBook
	}
	m, err := ReadMetadata(ctx, fsys, relPath)
	if errors.Is(err, ErrNotABook) || errors.Is(err, vfs.ErrNotFound) {
		return vfs.FileInfo{}, Metadata{}, ErrNoBook
	}
	return fi, m, err
}

// tidy trims a field and turns every run of white space into one space.
func tidy(s string) string { return strings.Join(strings.Fields(s), " ") }

// tidyAuthors tidies each name, drops the blank ones, and keeps a name given
// twice once, whatever its case.
func tidyAuthors(names []string) []string {
	out := make([]string, 0, len(names))
	for _, name := range names {
		name = tidy(name)
		if name != "" && !slices.ContainsFunc(out, func(kept string) bool { return strings.EqualFold(kept, name) }) {
			out = append(out, name)
		}
	}
	return out
}

// cleanDetails tidies what a person typed and holds it to the bounds a book's
// own fields are held to. A book in no series has no number.
func cleanDetails(d Details) (Details, error) {
	out := Details{Title: tidy(d.Title), Authors: tidyAuthors(d.Authors), Series: tidy(d.Series), SeriesIndex: d.SeriesIndex}
	if out.Title == "" {
		return Details{}, fmt.Errorf("%w: a title is required", ErrInvalidDetails)
	}
	if len(out.Authors) > maxAuthors {
		return Details{}, fmt.Errorf("%w: a book can have at most %d authors", ErrInvalidDetails, maxAuthors)
	}
	for _, field := range append([]string{out.Title, out.Series}, out.Authors...) {
		if len(field) > maxFieldBytes {
			return Details{}, fmt.Errorf("%w: a field is over %d bytes", ErrInvalidDetails, maxFieldBytes)
		}
		if strings.ContainsFunc(field, unicode.IsControl) {
			return Details{}, fmt.Errorf("%w: a field holds a control character", ErrInvalidDetails)
		}
	}
	if out.Series == "" {
		out.SeriesIndex = 0
	}
	if math.IsNaN(out.SeriesIndex) || math.IsInf(out.SeriesIndex, 0) {
		return Details{}, fmt.Errorf("%w: the number in the series is not a number", ErrInvalidDetails)
	}
	return out, nil
}
