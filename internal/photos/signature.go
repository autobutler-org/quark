package photos

// A saved signature (#4642) is the markup editor's one stamp per account: the
// person draws their signature once on a pad, and the Signature tool places
// it on any photo afterward. It is pen strokes in a unit box, and placing it
// turns each stroke into an ordinary pen mark scaled into the box the person
// chose, so POST /photos/edit/markup renders it like any other mark and the
// Quark never draws a signature as such.
//
// It is kept the way presets are: one hidden JSON file in the account's home,
// users/<username>/.quark-photo-signature.json, read and written through the
// internal drive's VFS, so no database table holds it.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"path"

	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrInvalidSignature is a signature with no strokes, too many, or a point or
// a size out of range.
var ErrInvalidSignature error = serverutil.NewHttpError(http.StatusBadRequest, "invalid signature")

// MaxSignatureStrokes bounds how many strokes a signature holds, so placing
// one leaves room under MaxMarkupMarks for other marks.
const MaxSignatureStrokes = 32

// MaxSignaturePoints bounds how many points a signature holds over all its
// strokes.
const MaxSignaturePoints = 4096

// MinSignatureAspect and MaxSignatureAspect bound a signature's box, its width
// over its height.
const (
	MinSignatureAspect = 0.1
	MaxSignatureAspect = 10
)

// maxSignatureFileBytes bounds a signature file read back and a PUT body:
// MaxSignaturePoints points of two numbers each come to well under this.
const maxSignatureFileBytes = 1 << 20

// SignatureStroke is one line of a signature, the path the pen followed.
type SignatureStroke struct {
	// Points are in fractions of the signature's box, at least one.
	Points []MarkupPoint `json:"points"`
}

// Signature is an account's saved signature.
type Signature struct {
	// Aspect is the box's width over its height, so a placed signature keeps
	// its shape.
	Aspect float64 `json:"aspect" minimum:"0.1" maximum:"10"`
	// Width is the line's width as a fraction of the box's long side, above
	// 0 and at most MaxMarkupWidth.
	Width   float64           `json:"width" minimum:"0" maximum:"0.1"`
	Strokes []SignatureStroke `json:"strokes"`
}

// Validate reports whether s can be saved and placed.
func (s Signature) Validate() error {
	if !(s.Aspect >= MinSignatureAspect && s.Aspect <= MaxSignatureAspect) {
		return fmt.Errorf("%w: aspect out of range", ErrInvalidSignature)
	}
	if !(s.Width > 0 && s.Width <= MaxMarkupWidth) {
		return fmt.Errorf("%w: width out of range", ErrInvalidSignature)
	}
	if len(s.Strokes) == 0 || len(s.Strokes) > MaxSignatureStrokes {
		return fmt.Errorf("%w: from 1 to %d strokes", ErrInvalidSignature, MaxSignatureStrokes)
	}
	total := 0
	for i, stroke := range s.Strokes {
		if len(stroke.Points) == 0 {
			return fmt.Errorf("%w: stroke %d has no points", ErrInvalidSignature, i+1)
		}
		total += len(stroke.Points)
		for _, p := range stroke.Points {
			if !inUnit(p.X) || !inUnit(p.Y) {
				return fmt.Errorf("%w: stroke %d leaves its box", ErrInvalidSignature, i+1)
			}
		}
	}
	if total > MaxSignaturePoints {
		return fmt.Errorf("%w: at most %d points", ErrInvalidSignature, MaxSignaturePoints)
	}
	return nil
}

// inUnit reports whether v is a number from 0 to 1.
func inUnit(v float64) bool {
	return !math.IsNaN(v) && v >= 0 && v <= 1
}

// signatureFile is the JSON of an account's signature file.
type signatureFile struct {
	Version   int       `json:"version"`
	Signature Signature `json:"signature"`
}

// signaturePath is the account's signature file:
// users/<username>/.quark-photo-signature.json.
func signaturePath(username string) string {
	return path.Join(authutil.HomeRelPath(username), storageutil.PhotoSignatureFileName)
}

// ReadSignature reads an account's saved signature, or nil when it has none.
func ReadSignature(ctx context.Context, files vfs.VFS, username string) (*Signature, error) {
	f, err := files.Open(ctx, signaturePath(username))
	if errors.Is(err, vfs.ErrNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("open signature: %w", err)
	}
	defer func() { _ = f.Close() }()
	// The file is ours and small, but it sits in a folder its account can
	// write to, so it is read through a limit all the same.
	var file signatureFile
	if err := json.NewDecoder(io.LimitReader(f, maxSignatureFileBytes+1)).Decode(&file); err != nil {
		return nil, fmt.Errorf("read signature: %w", err)
	}
	return &file.Signature, nil
}

// SaveSignature replaces an account's saved signature with sig.
func SaveSignature(ctx context.Context, files vfs.VFS, username string, sig Signature) error {
	if err := sig.Validate(); err != nil {
		return err
	}
	if err := checkHome(ctx, files, username); err != nil {
		return err
	}
	body, err := json.Marshal(signatureFile{Version: fileVersion, Signature: sig})
	if err != nil {
		return err
	}
	if err := files.Write(ctx, signaturePath(username), bytes.NewReader(body), vfs.WriteOptions{
		ContentType: "application/json", ExpectedSize: int64(len(body)),
	}); err != nil {
		return fmt.Errorf("write signature: %w", err)
	}
	return nil
}

// DeleteSignature forgets an account's saved signature. An account with none
// is left as it is. Photos it was placed on keep it: a placed signature is
// pen marks rendered into the file.
func DeleteSignature(ctx context.Context, files vfs.VFS, username string) error {
	err := files.Delete(ctx, signaturePath(username), vfs.DeleteOptions{})
	if err != nil && !errors.Is(err, vfs.ErrNotFound) {
		return fmt.Errorf("delete signature: %w", err)
	}
	return nil
}
