// Package photogeometryutil corrects a photo's geometry (#4206): perspective,
// from two keystone sliders or four corners a person places, and a lens's
// barrel or pincushion distortion and vignetting, from manual sliders. It is
// classic math only, a projective transform and a polynomial lens model, and
// it renders on the Quark: the photo is decoded once and the result is
// encoded a band of rows at a time, so a 50 MP photo is never held twice.
// The rendered file finishes through photoeditutil, as a Save over the photo
// or a Save as copy. docs/architecture/photo-edits.md is the design, and the
// Flutter editor previews the same math in quark_widgets' PhotoGeometry.
package photogeometryutil

import (
	"context"
	"errors"
	"fmt"
	"io"
	"math"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

var (
	// ErrInvalidGeometry is a setting out of range, or four corners that do
	// not make a convex shape of some size.
	ErrInvalidGeometry = errors.New("invalid photo geometry")
	// ErrUnsupportedImage is a photo the Quark cannot decode, such as a HEIC
	// or a camera RAW file.
	ErrUnsupportedImage = errors.New("the Quark cannot edit photos in this format")
)

// Point is a place in a photo as fractions of its upright width and height:
// (0, 0) is the top-left corner and (1, 1) the bottom-right.
type Point struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
}

// Geometry is one geometry edit. The zero value changes nothing. Every
// slider runs from -1 to 1 with 0 at rest.
//
// The corrections apply in a fixed order, from the camera's side out: lens
// distortion and vignetting first, because they belong to the lens that took
// the photo; then perspective; then the crop to the clean rectangle.
type Geometry struct {
	// Vertical is the vertical keystone. Above 0 it widens the top of the
	// photo, which straightens a building leaning back; below 0 it widens
	// the bottom.
	Vertical float64 `json:"vertical"`
	// Horizontal is the horizontal keystone. Above 0 it heightens the right
	// side of the photo; below 0 the left.
	Horizontal float64 `json:"horizontal"`
	// Corners, when set, are four points in the lens-corrected photo, in the
	// order top-left, top-right, bottom-right, bottom-left, that become the
	// photo's corners: lines a person lined them up with come out straight.
	// They take the place of Vertical and Horizontal.
	Corners []Point `json:"corners,omitempty"`
	// Distortion corrects the lens: above 0 it removes barrel distortion
	// (straight lines bowing out), below 0 pincushion (bowing in).
	Distortion float64 `json:"distortion"`
	// Vignette corrects the lens's falloff: above 0 it brightens the corners,
	// below 0 it darkens them.
	Vignette float64 `json:"vignette"`
	// CropToClean crops the result to the largest rectangle, in the photo's
	// own proportions and centered, that has no empty area in it.
	CropToClean bool `json:"cropToClean"`
}

// Validate reports whether g can be rendered.
func (g Geometry) Validate() error {
	for name, v := range map[string]float64{
		"vertical": g.Vertical, "horizontal": g.Horizontal,
		"distortion": g.Distortion, "vignette": g.Vignette,
	} {
		if math.IsNaN(v) || v < -1 || v > 1 {
			return fmt.Errorf("%w: %s must be between -1 and 1", ErrInvalidGeometry, name)
		}
	}
	if len(g.Corners) == 0 {
		return nil
	}
	if len(g.Corners) != 4 {
		return fmt.Errorf("%w: corners must be four points", ErrInvalidGeometry)
	}
	for _, c := range g.Corners {
		if math.IsNaN(c.X) || math.IsNaN(c.Y) || c.X < 0 || c.X > 1 || c.Y < 0 || c.Y > 1 {
			return fmt.Errorf("%w: corners must lie inside the photo", ErrInvalidGeometry)
		}
	}
	if !convexQuad(g.Corners) {
		return fmt.Errorf("%w: corners must make a convex shape covering at least %.0f%% of the photo",
			ErrInvalidGeometry, minCornerArea*100)
	}
	return nil
}

// RenderParams renders a geometry edit.
type RenderParams struct {
	// Source is the photo. It is read from the start, more than once.
	Source io.ReadSeeker
	// Name is the photo's file name, which names its metadata format.
	Name     string
	Geometry Geometry
	// Dest receives the rendered photo: a PNG for a PNG, a JPEG for anything
	// else.
	Dest io.Writer
}

// RenderResult describes a rendered photo.
type RenderResult struct {
	// Format is "jpeg" or "png".
	Format string
	// Width and Height are the rendered photo's size as stored, before any
	// EXIF orientation a JPEG carries over.
	Width, Height int
}

// Render decodes the photo and writes it corrected. A JPEG keeps its EXIF,
// orientation included, and its color profile, so the result is stored in
// the source's own frame; other formats are written upright with no metadata.
func Render(params RenderParams) (RenderResult, error) {
	if err := params.Geometry.Validate(); err != nil {
		return RenderResult{}, err
	}
	r, err := prepare(params.Source, params.Name, params.Geometry)
	if err != nil {
		return RenderResult{}, err
	}
	if err := r.encode(params.Dest); err != nil {
		return RenderResult{}, err
	}
	w, h := r.outSize()
	return RenderResult{Format: r.outFormat, Width: w, Height: h}, nil
}

// SaveParams renders a geometry edit and finishes it.
type SaveParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears about the file written. Nil publishes nothing.
	Bus *eventbus.Bus
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Store finishes the edit and keeps the original.
	Store *photoeditutil.Store
	// Path is the photo's path on FS.
	Path string
	// AsCopy writes the result as a new photo instead of over this one.
	AsCopy bool
	// DestDir is, with AsCopy, the folder the copy goes to. Empty is the
	// photo's own.
	DestDir  string
	Geometry Geometry
}

// SaveResult is where the edit landed.
type SaveResult struct {
	// Path is the photo itself after a save over it, or the new copy.
	Path string
}

// Save renders the edit from the photo at Path and streams it into
// photoeditutil's Save or SaveCopy, so the original is kept or left alone
// exactly as for any other edit. Saving over a photo the Quark can only
// write as a JPEG (a WebP, say) is photoeditutil.ErrFormatMismatch, and the
// copy is the way to keep that edit.
func Save(params SaveParams) (SaveResult, error) {
	if err := params.Geometry.Validate(); err != nil {
		return SaveResult{}, err
	}
	f, err := params.FS.Open(params.Ctx, params.Path)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return SaveResult{}, photoeditutil.ErrNotFound
	}
	if err != nil {
		return SaveResult{}, err
	}
	defer func() { _ = f.Close() }()
	r, err := prepare(f, params.Path, params.Geometry)
	if err != nil {
		return SaveResult{}, err
	}

	pr, pw := io.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		pw.CloseWithError(r.encode(pw))
	}()
	result := SaveResult{Path: params.Path}
	if params.AsCopy {
		var copied photoeditutil.SaveCopyResult
		copied, err = params.Store.SaveCopy(photoeditutil.SaveCopyParams{
			Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Serial: params.Serial,
			Path: params.Path, DestDir: params.DestDir, Content: pr,
		})
		result.Path = copied.Path
	} else {
		_, err = params.Store.Save(photoeditutil.SaveParams{
			Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Serial: params.Serial,
			Path: params.Path, Content: pr,
		})
	}
	// A save that stopped reading early leaves the encoder blocked on the
	// pipe; this unblocks it.
	_ = pr.CloseWithError(errSaveFinished)
	<-done
	if err != nil {
		return SaveResult{}, err
	}
	return result, nil
}
