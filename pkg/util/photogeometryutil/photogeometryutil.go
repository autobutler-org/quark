// Package photogeometryutil corrects a photo's geometry (#4206): perspective,
// from two keystone sliders or four corners a person places, and a lens's
// barrel or pincushion distortion and vignetting, from manual sliders. It is
// classic math only, a projective transform and a polynomial lens model.
//
// The Quark renders both the preview and the save, so they cannot disagree.
// Preview draws a small copy of the photo for the editor to show while the
// sliders move; Save renders the photo at full size through photorenderutil,
// a band of rows at a time, so a 50 MP photo is never held twice, and
// finishes it through photoeditutil's Save or SaveCopy.
// docs/architecture/photo-edits.md is the design.
package photogeometryutil

import (
	"context"
	"fmt"
	"image"
	"image/jpeg"
	"io"
	"math"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrInvalidGeometry is a setting out of range, four corners that do not
// make a convex shape of some size, or a save with nothing to apply.
var ErrInvalidGeometry error = serverutil.NewHttpError(http.StatusBadRequest, "invalid photo geometry")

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

// IsIdentity reports whether g leaves the photo as it is. A crop alone has
// nothing to crop.
func (g Geometry) IsIdentity() bool {
	if g.Distortion != 0 || g.Vignette != 0 {
		return false
	}
	if len(g.Corners) == 4 {
		return isFullFrame(g.Corners)
	}
	return len(g.Corners) == 0 && g.Vertical == 0 && g.Horizontal == 0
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

// DefaultPreviewSide is the long side, in pixels, a preview is drawn at when
// its request does not say.
const DefaultPreviewSide = 1280

// MaxPreviewSide bounds a preview's long side, and so what one costs.
const MaxPreviewSide = 2048

// PreviewParams draws a small corrected copy of a photo.
type PreviewParams struct {
	// Source is the photo. It is read from the start, more than once.
	Source io.ReadSeeker
	// Name is the photo's file name, which names its metadata format.
	Name     string
	Geometry Geometry
	// MaxSide is the preview's long side at most; a photo smaller than that
	// keeps its size. Zero is DefaultPreviewSide, and it is held to
	// MaxPreviewSide.
	MaxSide int
	// Dest receives the preview, an upright JPEG.
	Dest io.Writer
}

// PreviewResult describes a preview.
type PreviewResult struct {
	// Width and Height are the preview's upright size.
	Width, Height int
}

// Preview decodes the photo and writes it corrected, upright and no larger
// than MaxSide, as a JPEG with no metadata. It is the save's mapping drawn
// at a smaller size. A geometry that changes nothing draws the photo as it
// is, for the editor to start from.
func Preview(params PreviewParams) (PreviewResult, error) {
	if err := params.Geometry.Validate(); err != nil {
		return PreviewResult{}, err
	}
	photo, err := photorenderutil.Decode(params.Source, params.Name)
	if err != nil {
		return PreviewResult{}, err
	}
	out := preparePreview(photo, params.Geometry, previewSide(params.MaxSide))
	img := image.NewRGBA(image.Rect(0, 0, out.Width, out.Height))
	out.Renderer.Render(img)
	if err := jpeg.Encode(params.Dest, img, &jpeg.Options{Quality: previewQuality}); err != nil {
		return PreviewResult{}, err
	}
	return PreviewResult{Width: out.Width, Height: out.Height}, nil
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

// Save renders the correction from the photo at Path, at full size, and
// finishes the edit through photorenderutil.Save: over the photo, keeping
// its original, or as a copy. A geometry that changes nothing is
// ErrInvalidGeometry.
func Save(params SaveParams) (SaveResult, error) {
	if err := params.Geometry.Validate(); err != nil {
		return SaveResult{}, err
	}
	if params.Geometry.IsIdentity() {
		return SaveResult{}, errNothingToApply
	}
	saved, err := photorenderutil.Save(photorenderutil.SaveParams{
		Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Serial: params.Serial,
		Store: params.Store, Path: params.Path, AsCopy: params.AsCopy, DestDir: params.DestDir,
		Prepare: func(p *photorenderutil.Photo) (photorenderutil.Output, error) {
			return prepareFull(p, params.Geometry), nil
		},
	})
	if err != nil {
		return SaveResult{}, err
	}
	return SaveResult{Path: saved.Path}, nil
}
