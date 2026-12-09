// Package photoretouchutil retouches a photo by hand (#4207): it blurs the
// regions a person draws (a rectangle, an ellipse or a freehand shape), or
// breaks them into blocks, to hide a face or a house number before the photo
// is shared, and it takes the red out of eyes lit by a flash inside an
// ellipse drawn around each (#4512). It is classic image processing only, a
// Gaussian blur made of three box blurs, block averages and a per-pixel
// red threshold, with no detection of any kind. The blur and the blocks
// have a floor, set from the photo's size and the region's, so what they hide
// cannot be read back from the saved file.
//
// The edit is a list of regions applied in order, which the Flutter editor
// keeps as its undo history. The Quark renders the save from the photo
// through photorenderutil, a band of rows at a time, and each band applies
// only the regions that reach it. The Flutter editor previews the same math
// in quark_widgets' PhotoRetouchRenderer. docs/architecture/photo-edits.md is
// the design.
package photoretouchutil

import (
	"context"
	"errors"
	"fmt"
	"io"
	"math"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrInvalidRetouch is an edit with no regions, or a region that is out of
// range or not a shape.
var ErrInvalidRetouch = errors.New("invalid photo retouch")

// Effect is what a region does to the pixels inside it.
type Effect string

const (
	// EffectBlur blurs the region.
	EffectBlur Effect = "blur"
	// EffectPixelate replaces the region with averaged square blocks.
	EffectPixelate Effect = "pixelate"
	// EffectRedEye takes the red out of the red-dominant pixels inside an
	// ellipse drawn around an eye lit by a flash. It ignores the strength.
	EffectRedEye Effect = "redEye"
)

// Shape is how a region's points outline it.
type Shape string

const (
	// ShapeRectangle is the rectangle with two opposite corners at the
	// region's two points.
	ShapeRectangle Shape = "rectangle"
	// ShapeEllipse is the ellipse filling that rectangle.
	ShapeEllipse Shape = "ellipse"
	// ShapeFreehand is the closed outline through the region's points, in
	// order. Where it crosses itself, the even-odd rule decides.
	ShapeFreehand Shape = "freehand"
)

// MaxRegions bounds how many regions one edit holds.
const MaxRegions = 64

// MaxPoints bounds how many points one freehand region holds.
const MaxPoints = 2048

// Point is a place in a photo as fractions of its upright width and height:
// (0, 0) is the top-left corner and (1, 1) the bottom-right.
type Point struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
}

// Region is one region a person drew, and what it does.
type Region struct {
	Effect Effect `json:"effect"`
	Shape  Shape  `json:"shape"`
	// Points outline the region: two opposite corners for a rectangle or an
	// ellipse, at least three for a freehand shape.
	Points []Point `json:"points"`
	// Strength runs from 0, the floor that keeps what is hidden unreadable,
	// to 1, four times as strong.
	Strength float64 `json:"strength"`
}

// Retouch is one retouch edit: its regions, applied in order, so a later one
// works on what the earlier ones left.
type Retouch struct {
	Regions []Region `json:"regions"`
}

// Validate reports whether r can be rendered.
func (r Retouch) Validate() error {
	if len(r.Regions) == 0 {
		return fmt.Errorf("%w: nothing to apply", ErrInvalidRetouch)
	}
	if len(r.Regions) > MaxRegions {
		return fmt.Errorf("%w: at most %d regions", ErrInvalidRetouch, MaxRegions)
	}
	for i, region := range r.Regions {
		if err := region.validate(); err != nil {
			return fmt.Errorf("%w: region %d: %w", ErrInvalidRetouch, i+1, err)
		}
	}
	return nil
}

// RenderParams renders a retouch edit.
type RenderParams struct {
	// Ctx stops rendering when canceled. Nil never cancels.
	Ctx context.Context
	// Source is the photo. It is read from the start, more than once.
	Source io.ReadSeeker
	// Name is the photo's file name, which names its metadata format.
	Name    string
	Retouch Retouch
	// Dest receives the rendered photo: a PNG for a PNG, a JPEG for anything
	// else.
	Dest io.Writer
}

// RenderResult describes a rendered photo.
type RenderResult struct {
	// Format is "jpeg" or "png".
	Format string
	// Width and Height are the rendered photo's size as stored.
	Width, Height int
}

// Render decodes the photo and writes it retouched, as photorenderutil
// encodes it.
func Render(params RenderParams) (RenderResult, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return RenderResult{}, err
		}
	}
	if err := params.Retouch.Validate(); err != nil {
		return RenderResult{}, err
	}
	photo, err := photorenderutil.Decode(params.Source, params.Name)
	if err != nil {
		return RenderResult{}, err
	}
	out := prepare(params.Ctx, photo, params.Retouch)
	encoded, err := photorenderutil.Encode(photorenderutil.EncodeParams{
		Ctx: params.Ctx, Photo: photo, Output: out, Dest: params.Dest,
	})
	if err != nil {
		return RenderResult{}, err
	}
	return RenderResult{Format: encoded.Format, Width: encoded.Width, Height: encoded.Height}, nil
}

// SaveParams renders a retouch edit and finishes it.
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
	DestDir string
	Retouch Retouch
}

// SaveResult is where the edit landed.
type SaveResult struct {
	// Path is the photo itself after a save over it, or the new copy.
	Path string
}

// Save renders the edit from the photo at Path and finishes it through
// photorenderutil.Save: over the photo, keeping its original, or as a copy.
func Save(params SaveParams) (SaveResult, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return SaveResult{}, err
		}
	}
	if err := params.Retouch.Validate(); err != nil {
		return SaveResult{}, err
	}
	saved, err := photorenderutil.Save(photorenderutil.SaveParams{
		Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Serial: params.Serial,
		Store: params.Store, Path: params.Path, AsCopy: params.AsCopy, DestDir: params.DestDir,
		Prepare: func(p *photorenderutil.Photo) (photorenderutil.Output, error) {
			return prepare(params.Ctx, p, params.Retouch), nil
		},
	})
	if err != nil {
		return SaveResult{}, err
	}
	return SaveResult{Path: saved.Path}, nil
}

// BlurSigma is the Gaussian blur's standard deviation, in pixels, for a
// region whose bounding box is regionW × regionH pixels in a photo whose long
// side is longSide pixels, at strength 0 to 1. The floor is the larger of a
// share of the photo's long side and a share of the region's short side, so
// a face or a line of text drawn around closely is blurred past reading
// whatever its size; the ceiling bounds the work.
func BlurSigma(longSide, regionW, regionH int, strength float64) float64 {
	floor := math.Max(minBlurSigma*float64(longSide), float64(min(regionW, regionH))/blurRegionDivisor)
	return math.Min(floor*(1+strengthRange*strength), maxBlurSigma*float64(longSide))
}

// BlockSize is the pixelation's block side, in pixels, as BlurSigma sets the
// blur's: a share of the photo's long side or of the region's short side,
// whichever is larger, at least two pixels.
func BlockSize(longSide, regionW, regionH int, strength float64) int {
	floor := math.Max(minBlockShare*float64(longSide), float64(min(regionW, regionH))/blockRegionDivisor)
	return max(2, int(math.Round(math.Min(floor*(1+strengthRange*strength), maxBlockShare*float64(longSide)))))
}
