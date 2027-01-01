package photos

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"golang.org/x/image/draw"
	"image"
	"image/color"
	"image/gif"
	"image/jpeg"
	"io"
	"math"
	"net/http"
	"path"
	"slices"
	"strings"
	"time"
)

// maxMontageNames bounds how many " (n)" names a collage or an animation
// tries before it gives up on finding a free one.
const maxMontageNames = 100

var (
	// ErrInvalidMontage is a collage or animation request that asks for
	// something it cannot have: too few or too many photos, a size, border,
	// speed or rectangle out of range, or a folder inside Quark's own
	// bookkeeping.
	ErrInvalidMontage error = serverutil.NewHttpError(http.StatusBadRequest, "invalid collage or animation")
	// ErrUndecodable is a photo the Quark cannot decode, such as a damaged
	// or oversized one. A collage or an animation leaves such a photo
	// out and names it; it fails with this error only when too few are left.
	ErrUndecodable error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "the Quark cannot decode this photo")
	// ErrNoFreeMontageName is a collage or animation whose every candidate
	// name is taken.
	ErrNoFreeMontageName error = serverutil.NewHttpError(http.StatusConflict, "no free name for the new file")
)

// MontageSource is a library photo a collage or an animation is made from.
type MontageSource struct {
	// Serial is the device the photo is on, empty for the internal drive.
	Serial string
	// RelPath is the photo's path on that device.
	RelPath string
}

// NormRect is a rectangle in fractions of what it lies in, 0 to 1 on each
// axis, so the app's preview and the Quark's render agree at any size.
type NormRect struct {
	X, Y, W, H float64
}

// valid reports whether r has an area and lies within the unit square.
func (r NormRect) valid() bool {
	const slack = 1e-6
	return r.W > 0 && r.H > 0 && r.X >= -slack && r.Y >= -slack &&
		r.X+r.W <= 1+slack && r.Y+r.H <= 1+slack
}

// clamp pulls r inside the unit square, so rounding in a client cannot ask
// for a pixel past the edge.
func (r NormRect) clamp() NormRect {
	x0, y0 := max(r.X, 0), max(r.Y, 0)
	x1, y1 := min(r.X+r.W, 1), min(r.Y+r.H, 1)
	return NormRect{X: x0, Y: y0, W: x1 - x0, H: y1 - y0}
}

// montageDest is where a collage or an animation is written: the folder
// asked for on the first photo's device, or that photo's own folder.
type montageDest struct {
	ctx    context.Context
	fsys   vfs.VFS
	bus    *eventbus.Bus
	serial string
	dir    string
	stem   string
	ext    string
}

// newMontageDest resolves the destination of a file made from first, named
// after it with suffix ("IMG_1 collage.jpg"). destDir is a folder on first's
// device; empty is first's own.
func newMontageDest(ctx context.Context, registry vfs.Registry, bus *eventbus.Bus, first MontageSource, destDir, suffix, ext string) (montageDest, error) {
	fsys, err := vfs.FilesFS(registry, first.Serial)
	if err != nil {
		return montageDest{}, err
	}
	src := accessutil.Canonical(first.RelPath)
	dir := path.Dir(src)
	if destDir != "" {
		dir = accessutil.Canonical(destDir)
	}
	if dir == "." {
		dir = ""
	}
	if slices.ContainsFunc(strings.Split(dir, "/"), storageutil.IsInternalName) {
		return montageDest{}, fmt.Errorf("%w: %q is not a folder a photo can go in", ErrInvalidMontage, destDir)
	}
	stem := strings.TrimSuffix(path.Base(src), path.Ext(src)) + " " + suffix
	return montageDest{ctx: ctx, fsys: fsys, bus: bus, serial: first.Serial, dir: dir, stem: stem, ext: ext}, nil
}

// write streams what encode produces to a name nothing has, numbered
// " (1)", " (2)" when taken, and publishes the new file. It never replaces a
// file. Nothing is held in memory but the encoder's own state: the encoder
// writes into a pipe that the namespace reads.
func (d montageDest) write(encode func(io.Writer) error) (string, error) {
	for i := range maxMontageNames {
		name := d.stem + d.ext
		if i > 0 {
			name = fmt.Sprintf("%s (%d)%s", d.stem, i, d.ext)
		}
		dest := path.Join(d.dir, name)
		if _, err := d.fsys.Stat(d.ctx, dest); err == nil {
			continue
		} else if !errors.Is(err, vfs.ErrNotFound) {
			return "", err
		}
		err := d.writeOnce(dest, encode)
		if errors.Is(err, vfs.ErrConflict) {
			continue
		}
		if err != nil {
			return "", err
		}
		if d.bus != nil {
			d.bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: dest, DeviceSerial: d.serial})
		}
		return dest, nil
	}
	return "", ErrNoFreeMontageName
}

// writeOnce streams encode into a fresh pipe for one exclusive write attempt
// and waits for the encoder goroutine to exit before returning.
func (d montageDest) writeOnce(dest string, encode func(io.Writer) error) error {
	pr, pw := io.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		_ = pw.CloseWithError(encode(pw))
	}()
	err := d.fsys.Write(d.ctx, dest, pr, vfs.WriteOptions{IfNoneMatch: "*"})
	_ = pr.Close()
	<-done
	return err
}

// montagePhoto is one decoded source photo, held only while it is drawn.
type montagePhoto struct {
	img image.Image
	// orientation is the EXIF orientation the decoder did not apply.
	orientation int
	// quarters is the user's rotation on top of it, clockwise.
	quarters int64
}

// openMontagePhoto decodes the photo at src as the library shows it: its
// EXIF orientation and the user's rotation from queries (nil for none) are
// recorded, to be applied to the small drawn result rather than to the
// full-size source. A camera RAW is decoded through [DecodeRaw], as its
// thumbnail is. A photo that does not exist is [vfs.ErrNotFound]; one that
// exists but does not decode is [ErrUndecodable].
func openMontagePhoto(ctx context.Context, registry vfs.Registry, queries db.Querier, src MontageSource) (montagePhoto, error) {
	fsys, err := vfs.FilesFS(registry, src.Serial)
	if err != nil {
		return montagePhoto{}, err
	}
	var quarters int64
	if queries != nil {
		rq, err := queries.GetPhotoRotation(ctx, db.GetPhotoRotationParams{DeviceSerial: src.Serial, RelPath: src.RelPath})
		switch {
		case err == nil:
			quarters = rq
		case !errors.Is(err, sql.ErrNoRows):
			return montagePhoto{}, fmt.Errorf("get photo rotation: %w", err)
		}
	}
	if _, err := fsys.Stat(ctx, src.RelPath); err != nil {
		return montagePhoto{}, err
	}
	if IsRawFile(src.RelPath) {
		if recipe, recErr := SavedRawDevelop(ctx, fsys, src.RelPath); recErr == nil && recipe != nil {
			developed, err := DevelopRawImage(DevelopRawImageParams{
				Ctx: ctx, FS: fsys, RelPath: src.RelPath, Recipe: *recipe, MaxSide: PreviewLongEdge,
			})
			if err != nil {
				if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
					return montagePhoto{}, err
				}
				return montagePhoto{}, fmt.Errorf("%w: %s: %w", ErrUndecodable, src.RelPath, err)
			}
			return montagePhoto{img: developed.Image, orientation: 1, quarters: quarters}, nil
		}
		res, err := DecodeRaw(DecodeRawParams{Ctx: ctx, FS: fsys, RelPath: src.RelPath})
		if err != nil {
			if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
				return montagePhoto{}, err
			}
			return montagePhoto{}, fmt.Errorf("%w: %s: %w", ErrUndecodable, src.RelPath, err)
		}
		return montagePhoto{img: res.Image, orientation: res.Orientation, quarters: quarters}, nil
	}
	f, err := fsys.Open(ctx, src.RelPath)
	if err != nil {
		return montagePhoto{}, err
	}
	defer f.Close()
	img, _, err := DecodeImage(f)
	if err != nil {
		return montagePhoto{}, fmt.Errorf("%w: %s: %w", ErrUndecodable, src.RelPath, err)
	}
	return montagePhoto{img: img, orientation: sourceOrientation(f, ImageFormatFromPath(src.RelPath)), quarters: quarters}, nil
}

// userOrientation is the EXIF orientation that turns an image by the user's
// rotation.
func (p montagePhoto) userOrientation() int {
	return [4]int{1, 6, 3, 8}[((p.quarters%4)+4)%4]
}

// shownSize is the photo's size as the library shows it.
func (p montagePhoto) shownSize() (int, int) {
	w, h := p.img.Bounds().Dx(), p.img.Bounds().Dy()
	if swapsAxes(p.orientation) != swapsAxes(p.userOrientation()) {
		return h, w
	}
	return w, h
}

// coverCrop is the centered part of the photo, as shown, with the aspect
// ratio of a w × h tile.
func (p montagePhoto) coverCrop(w, h int) NormRect {
	sw, sh := p.shownSize()
	tile, photo := float64(w)/float64(h), float64(sw)/float64(sh)
	if photo > tile {
		cw := tile / photo
		return NormRect{X: (1 - cw) / 2, W: cw, H: 1}
	}
	ch := photo / tile
	return NormRect{Y: (1 - ch) / 2, W: 1, H: ch}
}

// draw scales the part crop of the photo, as shown, into r of dst; nil crop
// is [montagePhoto.coverCrop]. The crop is mapped back into the source's own
// orientation and scaled there, and only the tile-sized result is turned.
func (p montagePhoto) draw(dst *image.RGBA, r image.Rectangle, crop *NormRect) {
	if r.Empty() {
		return
	}
	c := p.coverCrop(r.Dx(), r.Dy())
	if crop != nil {
		c = crop.clamp()
	}
	user := p.userOrientation()
	ux0, uy0 := sourcePoint(user, c.X, c.Y)
	ux1, uy1 := sourcePoint(user, c.X+c.W, c.Y+c.H)
	x0, y0 := sourcePoint(p.orientation, ux0, uy0)
	x1, y1 := sourcePoint(p.orientation, ux1, uy1)
	b := p.img.Bounds()
	src := image.Rect(
		b.Min.X+int(min(x0, x1)*float64(b.Dx())), b.Min.Y+int(min(y0, y1)*float64(b.Dy())),
		b.Min.X+int(max(x0, x1)*float64(b.Dx())+0.5), b.Min.Y+int(max(y0, y1)*float64(b.Dy())+0.5),
	).Intersect(b)
	if src.Empty() {
		return
	}
	tw, th := r.Dx(), r.Dy()
	if swapsAxes(p.orientation) != swapsAxes(user) {
		tw, th = th, tw
	}
	tile := applyExifOrientation(applyExifOrientation(scaleRegion(p.img, src, tw, th), p.orientation), user)
	draw.Draw(dst, r, tile, tile.Bounds().Min, draw.Src)
}

// sourcePoint maps a point of the image an EXIF orientation shows back to the
// point of the source it came from, both in fractions of the image.
func sourcePoint(orientation int, u, v float64) (float64, float64) {
	switch orientation {
	case 2:
		return 1 - u, v
	case 3:
		return 1 - u, 1 - v
	case 4:
		return u, 1 - v
	case 5:
		return v, u
	case 6:
		return v, 1 - u
	case 7:
		return 1 - v, 1 - u
	case 8:
		return 1 - v, u
	}
	return u, v
}

// scaleRegion scales region r of src to w × h. Shrinking averages every
// source pixel into the one it lands in, a row of output at a time, so it
// needs a row of sums beyond the w × h result whatever the source's size; a
// kernel scaler's buffer of output width × source height would cost hundreds
// of megabytes for one large tile. Growing, where a box has nothing to
// average, is bilinear.
func scaleRegion(src image.Image, r image.Rectangle, w, h int) *image.RGBA {
	dst := image.NewRGBA(image.Rect(0, 0, w, h))
	sw, sh := r.Dx(), r.Dy()
	if sw < w || sh < h {
		draw.ApproxBiLinear.Scale(dst, dst.Bounds(), src, r, draw.Src, nil)
		return dst
	}
	bin := make([]int, sw)
	perBin := make([]uint64, w)
	for sx := range sw {
		bin[sx] = sx * w / sw
		perBin[bin[sx]]++
	}
	at := rgbAt(src)
	sums := make([]uint64, 3*w)
	for dy := range h {
		clear(sums)
		sy0, sy1 := dy*sh/h, (dy+1)*sh/h
		for sy := sy0; sy < sy1; sy++ {
			for sx := range sw {
				cr, cg, cb := at(r.Min.X+sx, r.Min.Y+sy)
				i := 3 * bin[sx]
				sums[i] += uint64(cr)
				sums[i+1] += uint64(cg)
				sums[i+2] += uint64(cb)
			}
		}
		row := dst.Pix[dy*dst.Stride:]
		rows := uint64(sy1 - sy0)
		for dx := range w {
			n := perBin[dx] * rows
			row[4*dx] = uint8(sums[3*dx] / n)
			row[4*dx+1] = uint8(sums[3*dx+1] / n)
			row[4*dx+2] = uint8(sums[3*dx+2] / n)
			row[4*dx+3] = 0xff
		}
	}
	return dst
}

// rgbAt reads 8-bit color from img, straight from the pixel buffer for the
// types the decoders hand back, so a large source is not read through an
// interface value per pixel.
func rgbAt(img image.Image) func(x, y int) (uint8, uint8, uint8) {
	switch m := img.(type) {
	case *image.YCbCr:
		return func(x, y int) (uint8, uint8, uint8) {
			yi, ci := m.YOffset(x, y), m.COffset(x, y)
			return color.YCbCrToRGB(m.Y[yi], m.Cb[ci], m.Cr[ci])
		}
	case *image.RGBA:
		return func(x, y int) (uint8, uint8, uint8) {
			i := m.PixOffset(x, y)
			return m.Pix[i], m.Pix[i+1], m.Pix[i+2]
		}
	case *image.NRGBA:
		return func(x, y int) (uint8, uint8, uint8) {
			i := m.PixOffset(x, y)
			return m.Pix[i], m.Pix[i+1], m.Pix[i+2]
		}
	case *image.Gray:
		return func(x, y int) (uint8, uint8, uint8) {
			g := m.Pix[m.PixOffset(x, y)]
			return g, g, g
		}
	}
	return func(x, y int) (uint8, uint8, uint8) {
		r, g, b, _ := img.At(x, y).RGBA()
		return uint8(r >> 8), uint8(g >> 8), uint8(b >> 8)
	}
}

// undecodableError names the photos left out when too few were left.
func undecodableError(skipped []MontageSource) error {
	names := make([]string, len(skipped))
	for i, s := range skipped {
		names[i] = path.Base(s.RelPath)
	}
	return fmt.Errorf("%w: %s", ErrUndecodable, strings.Join(names, ", "))
}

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
