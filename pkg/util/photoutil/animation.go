package photoutil

import (
	"context"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/gif"
	"io"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const (
	// MinAnimationFrames and MaxAnimationFrames bound how many photos an
	// animation plays.
	MinAnimationFrames = 2
	MaxAnimationFrames = 30
	// MaxAnimationSide is the longest side, in pixels, an animation is
	// rendered at. Every frame is held until the GIF is written: 30 frames
	// at 1080 × 1080 are 33 MiB.
	MaxAnimationSide = 1080
	// MinFrameDelay and MaxFrameDelay bound how long each photo shows. GIF
	// counts in hundredths of a second, and browsers slow anything under two
	// of them to a tenth.
	MinFrameDelay = 20 * time.Millisecond
	MaxFrameDelay = 10 * time.Second
)

// RenderAnimationParams describes an animation to render and save.
type RenderAnimationParams struct {
	Ctx      context.Context
	Registry vfs.Registry
	// Queries reads each photo's rotation. Nil reads none.
	Queries db.Querier
	// EventBus hears about the new file. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Sources are the photos in the order they play, [MinAnimationFrames] to
	// [MaxAnimationFrames] of them.
	Sources []MontageSource
	// FrameDelay is how long each photo shows.
	FrameDelay time.Duration
	// Bounce plays the photos forward and then back again; otherwise the
	// animation starts over after the last. Either way it repeats forever.
	Bounce bool
	// LongSide is the animation's longest side in pixels, at most
	// [MaxAnimationSide]; zero is that.
	LongSide int
	// DestDir is the folder on the first photo's device the animation goes
	// in. Empty is the first photo's own folder.
	DestDir string
}

// RenderAnimationResult is the saved animation.
type RenderAnimationResult struct {
	// Serial is the device the animation is on, the first photo's.
	Serial string
	// RelPath is the animation's path on that device.
	RelPath string
	// Skipped are the photos the Quark could not decode, left out of the
	// animation.
	Skipped []MontageSource
}

// RenderAnimation plays photos in order as a new looping GIF, "<first
// photo's name> animation.gif", numbered when taken. The source photos are
// not touched.
//
// The frame is the first decoded photo's shape, at most LongSide on its
// long side and never larger than that photo; every other photo is scaled
// to cover it and centered. Photos are decoded one at a time, and each
// frame is kept as 8-bit color, so memory is the frames, not the sources.
// A photo that does not decode is left out and named in Skipped; the
// animation fails with [ErrUndecodable] only when fewer than
// [MinAnimationFrames] are left. A photo that does not exist is
// [vfs.ErrNotFound].
func RenderAnimation(params RenderAnimationParams) (RenderAnimationResult, error) {
	longSide := params.LongSide
	if longSide == 0 {
		longSide = MaxAnimationSide
	}
	switch {
	case len(params.Sources) < MinAnimationFrames || len(params.Sources) > MaxAnimationFrames:
		return RenderAnimationResult{}, fmt.Errorf("%w: an animation plays %d to %d photos", ErrInvalidMontage, MinAnimationFrames, MaxAnimationFrames)
	case params.FrameDelay < MinFrameDelay || params.FrameDelay > MaxFrameDelay:
		return RenderAnimationResult{}, fmt.Errorf("%w: each photo shows for %s to %s", ErrInvalidMontage, MinFrameDelay, MaxFrameDelay)
	case longSide < 1 || longSide > MaxAnimationSide:
		return RenderAnimationResult{}, fmt.Errorf("%w: an animation is 1 to %d pixels on its long side", ErrInvalidMontage, MaxAnimationSide)
	}
	first := params.Sources[0]
	dest, err := newMontageDest(params.Ctx, params.Registry, params.EventBus, first, params.DestDir, "animation", ".gif")
	if err != nil {
		return RenderAnimationResult{}, err
	}

	var frames []*image.Paletted
	var scratch *image.RGBA
	var skipped []MontageSource
	for _, src := range params.Sources {
		if err := params.Ctx.Err(); err != nil {
			return RenderAnimationResult{}, err
		}
		photo, err := openMontagePhoto(params.Ctx, params.Registry, params.Queries, src)
		if errors.Is(err, ErrUndecodable) {
			skipped = append(skipped, src)
			continue
		}
		if err != nil {
			return RenderAnimationResult{}, err
		}
		if scratch == nil {
			scratch = image.NewRGBA(animationBounds(photo, longSide))
		}
		photo.draw(scratch, scratch.Bounds(), nil)
		frames = append(frames, quantize(scratch))
	}
	if len(frames) < MinAnimationFrames {
		return RenderAnimationResult{}, undecodableError(skipped)
	}

	if params.Bounce {
		for i := len(frames) - 2; i > 0; i-- {
			frames = append(frames, frames[i])
		}
	}
	delay := int((params.FrameDelay + 5*time.Millisecond) / (10 * time.Millisecond))
	delays := make([]int, len(frames))
	for i := range delays {
		delays[i] = delay
	}
	relPath, err := dest.write(func(w io.Writer) error {
		return gif.EncodeAll(w, &gif.GIF{Image: frames, Delay: delays})
	})
	if err != nil {
		return RenderAnimationResult{}, err
	}
	return RenderAnimationResult{Serial: first.Serial, RelPath: relPath, Skipped: skipped}, nil
}

// animationBounds is the frame for an animation that starts with photo: its
// shape as shown, at most longSide and never larger than the photo.
func animationBounds(photo montagePhoto, longSide int) image.Rectangle {
	w, h := photo.shownSize()
	if long := max(w, h); long > longSide {
		w, h = max(1, w*longSide/long), max(1, h*longSide/long)
	}
	return image.Rect(0, 0, w, h)
}

// The GIF palette is a fixed 6 × 7 × 6 color cube (252 colors, green finer
// because the eye is), so a pixel's index is arithmetic rather than a
// search through 256 colors, which on a 1080-pixel frame is the difference
// between milliseconds and seconds on a small board. An ordered dither hides
// the steps.
const (
	paletteR, paletteG, paletteB = 6, 7, 6
)

// gifPalette is the color cube, indexed r × 42 + g × 6 + b.
var gifPalette = func() color.Palette {
	p := make(color.Palette, 0, paletteR*paletteG*paletteB)
	for r := range paletteR {
		for g := range paletteG {
			for b := range paletteB {
				p = append(p, color.RGBA{
					R: uint8(r * 255 / (paletteR - 1)),
					G: uint8(g * 255 / (paletteG - 1)),
					B: uint8(b * 255 / (paletteB - 1)),
					A: 0xff,
				})
			}
		}
	}
	return p
}()

// bayer4 is a 4 × 4 ordered-dither matrix in sixteenths.
var bayer4 = [16]int{0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5}

// quantize maps an RGBA frame onto [gifPalette] with an ordered dither.
func quantize(src *image.RGBA) *image.Paletted {
	b := src.Bounds()
	dst := image.NewPaletted(b, gifPalette)
	level := func(v uint8, levels, threshold int) int {
		// v × (levels − 1) / 255, rounded up by the threshold in sixteenths.
		return min((int(v)*(levels-1)*16+threshold*255)/(255*16), levels-1)
	}
	for y := b.Min.Y; y < b.Max.Y; y++ {
		for x := b.Min.X; x < b.Max.X; x++ {
			i := src.PixOffset(x, y)
			t := bayer4[(y&3)*4+(x&3)]
			r := level(src.Pix[i], paletteR, t)
			g := level(src.Pix[i+1], paletteG, t)
			bl := level(src.Pix[i+2], paletteB, t)
			dst.Pix[dst.PixOffset(x, y)] = uint8(r*paletteG*paletteB + g*paletteB + bl)
		}
	}
	return dst
}
