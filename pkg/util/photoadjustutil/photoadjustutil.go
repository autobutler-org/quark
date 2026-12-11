// Package photoadjustutil applies the light and color adjustments a person
// sets with sliders (#4204): highlights, shadows, whites, blacks, local
// contrast, vibrance and tint, each a number from -1 to 1 the person chose,
// 0 leaving the photo alone; and levels and curves (#4536), for the three
// channels together and for each on its own. There are no automatic values
// and no models: every adjustment is a fixed formula, written once in
// docs/architecture/photo-edits.md and once here.
//
// The Quark renders both the preview and the save, so they cannot disagree.
// Preview draws a small copy of the photo for the editor to show while the
// sliders move; Save renders the photo at full size through photorenderutil,
// a band of rows at a time, and finishes it through photoeditutil's Save or
// SaveCopy. Local contrast reads a mask, the photo's luminance averaged onto
// a small grid and blurred, that is built the same way from the full photo
// for both, so the preview shows what the save writes.
package photoadjustutil

import (
	"context"
	"image"
	"image/jpeg"
	"io"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrInvalidAdjustments is an adjustment outside its range, a curve that is
// not one, or a save with nothing to apply.
var ErrInvalidAdjustments error = serverutil.NewHttpError(http.StatusBadRequest, "invalid photo adjustments")

// Adjustments are the light and color sliders, each from -1 to 1, and the
// levels and curves. The zero value changes nothing.
type Adjustments struct {
	// Highlights brightens (above 0) or recovers (below 0) the bright tones,
	// most strongly at two-thirds luminance.
	Highlights float64 `json:"highlights"`
	// Shadows lifts (above 0) or deepens (below 0) the dark tones, most
	// strongly at one-third luminance.
	Shadows float64 `json:"shadows"`
	// Whites moves the white end of the tones, toward clipping above 0.
	Whites float64 `json:"whites"`
	// Blacks moves the black end of the tones, lifting black above 0.
	Blacks float64 `json:"blacks"`
	// LocalContrast brightens the parts of the photo whose surroundings are
	// dark and holds back those whose surroundings are bright, above 0, and
	// the reverse below 0.
	LocalContrast float64 `json:"localContrast"`
	// Vibrance raises the saturation of muted colors more than of saturated
	// ones, above 0, and lowers it below 0.
	Vibrance float64 `json:"vibrance"`
	// Tint shifts colors toward magenta above 0 and green below 0.
	Tint float64 `json:"tint"`
	// Levels move each channel's black point, white point and gamma.
	Levels Levels `json:"levels,omitzero"`
	// Curves map each channel through a curve the person drew.
	Curves Curves `json:"curves,omitzero"`
}

// Levels are a Level for the three channels together and one for each. A
// nil one changes nothing.
type Levels struct {
	RGB   *Level `json:"rgb,omitempty"`
	Red   *Level `json:"red,omitempty"`
	Green *Level `json:"green,omitempty"`
	Blue  *Level `json:"blue,omitempty"`
}

// Level maps a channel value v, from 0 to 1, to ((v − Black) / (White −
// Black))^(1/Gamma), held to 0 to 1. Black 0, White 1 and Gamma 1 change
// nothing.
type Level struct {
	// Black is the value that becomes black, from 0 to just below White.
	Black float64 `json:"black"`
	// White is the value that becomes white, up to 1.
	White float64 `json:"white"`
	// Gamma brightens the middle tones above 1 and darkens them below, from
	// MinGamma to MaxGamma.
	Gamma float64 `json:"gamma"`
}

// MinGamma and MaxGamma bound a Level's Gamma.
const (
	MinGamma = 0.1
	MaxGamma = 10
)

// Curves are a curve for the three channels together and one for each. An
// empty one changes nothing.
type Curves struct {
	RGB   []CurvePoint `json:"rgb,omitempty"`
	Red   []CurvePoint `json:"red,omitempty"`
	Green []CurvePoint `json:"green,omitempty"`
	Blue  []CurvePoint `json:"blue,omitempty"`
}

// CurvePoint is a point a person placed on a curve: the value X, from 0 to
// 1, becomes Y, from 0 to 1.
type CurvePoint struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
}

// MaxCurvePoints is how many points a curve can have.
const MaxCurvePoints = 16

// IsIdentity reports whether a changes nothing.
func (a Adjustments) IsIdentity() bool {
	for _, s := range a.sliders() {
		if s.value != 0 {
			return false
		}
	}
	for _, c := range a.channels() {
		if !levelIsIdentity(c.level) || !curveIsIdentity(c.curve) {
			return false
		}
	}
	return true
}

// Validate reports whether every slider is a number from -1 to 1, every
// level has its black point below its white point and a gamma from MinGamma
// to MaxGamma, and every curve has 2 to MaxCurvePoints points from 0 to 1
// whose x strictly rises, or none.
func (a Adjustments) Validate() error { return a.validate() }

// DefaultPreviewSide is the long side, in pixels, a preview is drawn at when
// its request does not say.
const DefaultPreviewSide = 1280

// MaxPreviewSide bounds a preview's long side, and so what one costs.
const MaxPreviewSide = 2048

// PreviewParams draws a small adjusted copy of a photo.
type PreviewParams struct {
	// Source is the photo. It is read from the start, more than once.
	Source io.ReadSeeker
	// Name is the photo's file name, which names its metadata format.
	Name        string
	Adjustments Adjustments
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

// Preview decodes the photo and writes it adjusted, upright and no larger
// than MaxSide, as a JPEG with no metadata. Adjustments that change nothing
// draw the photo as it is, for the editor to start from.
func Preview(params PreviewParams) (PreviewResult, error) {
	if err := params.Adjustments.validate(); err != nil {
		return PreviewResult{}, err
	}
	photo, err := photorenderutil.Decode(params.Source, params.Name)
	if err != nil {
		return PreviewResult{}, err
	}
	out := preparePreview(photo, params.Adjustments, previewSide(params.MaxSide))
	img := image.NewRGBA(image.Rect(0, 0, out.Width, out.Height))
	out.Renderer.Render(img)
	if err := jpeg.Encode(params.Dest, img, &jpeg.Options{Quality: previewQuality}); err != nil {
		return PreviewResult{}, err
	}
	return PreviewResult{Width: out.Width, Height: out.Height}, nil
}

// SaveParams renders adjustments and finishes the edit.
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
	DestDir     string
	Adjustments Adjustments
}

// SaveResult is where the edit landed.
type SaveResult struct {
	// Path is the photo itself after a save over it, or the new copy.
	Path string
}

// Save renders the adjustments from the photo at Path, at full size, and
// finishes the edit through photorenderutil.Save: over the photo, keeping
// its original, or as a copy. Adjustments that change nothing are
// ErrInvalidAdjustments.
func Save(params SaveParams) (SaveResult, error) {
	if err := params.Adjustments.validate(); err != nil {
		return SaveResult{}, err
	}
	if params.Adjustments.IsIdentity() {
		return SaveResult{}, errNothingToApply
	}
	saved, err := photorenderutil.Save(photorenderutil.SaveParams{
		Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Serial: params.Serial,
		Store: params.Store, Path: params.Path, AsCopy: params.AsCopy, DestDir: params.DestDir,
		Prepare: func(p *photorenderutil.Photo) (photorenderutil.Output, error) {
			return prepareFull(p, params.Adjustments), nil
		},
	})
	if err != nil {
		return SaveResult{}, err
	}
	return SaveResult{Path: saved.Path}, nil
}
