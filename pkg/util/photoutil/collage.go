package photoutil

import (
	"context"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"math"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
	"golang.org/x/image/draw"
)

const (
	// MinCollageTiles and MaxCollageTiles bound how many photos a collage
	// holds.
	MinCollageTiles = 2
	MaxCollageTiles = 9
	// MaxCollageSide is the longest side, in pixels, a collage is rendered
	// at. The canvas is the one buffer that grows with the request: 4096 ×
	// 4096 is 64 MiB of RGBA.
	MaxCollageSide = 4096
	// MaxCollageBorder is the widest border, in pixels.
	MaxCollageBorder = 256
	// collageQuality is the JPEG quality a collage is saved at.
	collageQuality = 90
)

// CollageTile is one photo's place in a collage.
type CollageTile struct {
	// Rect is where the tile sits, in fractions of the canvas. The border is
	// taken out of it as [RenderCollage] describes.
	Rect NormRect
	// Source is the photo in the tile.
	Source MontageSource
	// Crop is the part of the photo, as the library shows it, the tile
	// shows. Nil is the centered part with the tile's aspect ratio.
	Crop *NormRect
}

// RenderCollageParams describes a collage to render and save.
type RenderCollageParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	// Queries reads each photo's rotation. Nil reads none.
	Queries db.Querier
	// EventBus hears about the new file. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Tiles are the photos and where they go, [MinCollageTiles] to
	// [MaxCollageTiles] of them.
	Tiles []CollageTile
	// Width and Height are the collage's size in pixels, each at most
	// [MaxCollageSide].
	Width, Height int
	// Border is the gap around and between the tiles, in pixels.
	Border int
	// BorderColor fills the gaps.
	BorderColor color.RGBA
	// DestDir is the folder on the first tile's device the collage goes in.
	// Empty is the first tile's photo's own folder.
	DestDir string
}

// RenderCollageResult is the saved collage.
type RenderCollageResult struct {
	// Serial is the device the collage is on, the first tile's.
	Serial string
	// RelPath is the collage's path on that device.
	RelPath string
	// Skipped are the photos the Quark could not decode, whose tiles were
	// left the border color.
	Skipped []MontageSource
}

// RenderCollage draws photos into tiles and saves the result as a new JPEG,
// "<first photo's name> collage.jpg", numbered when taken. The source
// photos are not touched.
//
// Photos are decoded one at a time and each is scaled straight into its
// tile, so memory is the canvas plus one source, however many photos there
// are. A photo that does not decode is left out and named in Skipped; the
// collage fails with [ErrUndecodable] only when none decodes. A photo that
// does not exist is [vfs.ErrNotFound].
func RenderCollage(params RenderCollageParams) (RenderCollageResult, error) {
	if err := validateCollage(params); err != nil {
		return RenderCollageResult{}, err
	}
	first := params.Tiles[0].Source
	dest, err := newMontageDest(params.Ctx, params.Registry, params.EventBus, first, params.DestDir, "collage", ".jpg")
	if err != nil {
		return RenderCollageResult{}, err
	}

	canvas := image.NewRGBA(image.Rect(0, 0, params.Width, params.Height))
	draw.Draw(canvas, canvas.Bounds(), image.NewUniform(params.BorderColor), image.Point{}, draw.Src)
	var skipped []MontageSource
	for _, tile := range params.Tiles {
		if err := params.Ctx.Err(); err != nil {
			return RenderCollageResult{}, err
		}
		photo, err := openMontagePhoto(params.Ctx, params.Registry, params.Queries, tile.Source)
		if errors.Is(err, ErrUndecodable) {
			skipped = append(skipped, tile.Source)
			continue
		}
		if err != nil {
			return RenderCollageResult{}, err
		}
		photo.draw(canvas, collageTileRect(tile.Rect, params.Width, params.Height, params.Border), tile.Crop)
	}
	if len(skipped) == len(params.Tiles) {
		return RenderCollageResult{}, undecodableError(skipped)
	}

	relPath, err := dest.write(func(w io.Writer) error {
		return jpeg.Encode(w, canvas, &jpeg.Options{Quality: collageQuality})
	})
	if err != nil {
		return RenderCollageResult{}, err
	}
	return RenderCollageResult{Serial: first.Serial, RelPath: relPath, Skipped: skipped}, nil
}

// validateCollage refuses a collage out of range, as [ErrInvalidMontage].
func validateCollage(params RenderCollageParams) error {
	switch {
	case len(params.Tiles) < MinCollageTiles || len(params.Tiles) > MaxCollageTiles:
		return fmt.Errorf("%w: a collage holds %d to %d photos", ErrInvalidMontage, MinCollageTiles, MaxCollageTiles)
	case params.Width < 1 || params.Height < 1 || params.Width > MaxCollageSide || params.Height > MaxCollageSide:
		return fmt.Errorf("%w: a collage is 1 to %d pixels a side", ErrInvalidMontage, MaxCollageSide)
	case params.Border < 0 || params.Border > MaxCollageBorder || 2*params.Border >= min(params.Width, params.Height):
		return fmt.Errorf("%w: the border is 0 to %d pixels, and less than half the collage", ErrInvalidMontage, MaxCollageBorder)
	}
	for i, tile := range params.Tiles {
		if !tile.Rect.valid() || (tile.Crop != nil && !tile.Crop.valid()) {
			return fmt.Errorf("%w: tile %d lies outside 0 to 1", ErrInvalidMontage, i+1)
		}
		if tile.Source.RelPath == "" {
			return fmt.Errorf("%w: tile %d has no photo", ErrInvalidMontage, i+1)
		}
	}
	return nil
}

// collageTileRect is a tile's pixels on a width × height canvas with a
// border of border pixels: the tile rectangles are laid over the canvas
// inset by half the border, and each tile is inset by the other half, so
// the gap is border wide at the edges and between tiles alike. The app's
// preview lays tiles out the same way.
func collageTileRect(r NormRect, width, height, border int) image.Rectangle {
	lo, hi := border/2, border-border/2
	innerW, innerH := float64(width-border), float64(height-border)
	x0 := lo + int(math.Round(r.X*innerW)) + hi
	y0 := lo + int(math.Round(r.Y*innerH)) + hi
	x1 := lo + int(math.Round((r.X+r.W)*innerW)) - lo
	y1 := lo + int(math.Round((r.Y+r.H)*innerH)) - lo
	if x0 >= x1 || y0 >= y1 {
		return image.Rectangle{}
	}
	return image.Rect(x0, y0, x1, y1).Intersect(image.Rect(0, 0, width, height))
}
