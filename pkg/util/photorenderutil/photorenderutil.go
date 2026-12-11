// Package photorenderutil is the render pipeline a photo editing tool that
// renders on the Quark finishes through. It decodes the photo once and shows
// it to the tool upright, by its EXIF orientation. The tool draws its output
// a rectangle at a time. The pipeline encodes that output band by band, so
// the result is never held whole beside the source. A JPEG stays a JPEG in
// its stored frame and keeps its EXIF (orientation included), ICC profile,
// JFIF and comments; the EXIF's embedded thumbnail and maker note are blanked,
// because they would still show the photo as it was before the edit. A PNG
// stays a PNG, and anything else is written as a JPEG. Save streams the
// result into photoeditutil's Save or SaveCopy, so the kept original, Revert,
// events and backups work as for any edit. docs/architecture/photo-edits.md
// is the design.
package photorenderutil

import (
	"context"
	"errors"
	"fmt"
	"image"
	"image/color"
	"io"
	"math"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/photoeditutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrUnsupportedImage is a photo the Quark cannot decode, such as a HEIC or
// a camera RAW file.
var ErrUnsupportedImage error = serverutil.NewHttpError(http.StatusUnsupportedMediaType, "the Quark cannot edit photos in this format")

// Photo is a decoded photo, seen upright. Coordinates count from its top-left
// corner as a person sees it, whatever EXIF orientation the file carries.
type Photo struct {
	fetch       fetchFunc
	orientation int
	srcW, srcH  int
	// outFormat is "jpeg" or "png".
	outFormat string
	// keepStored writes the output in the source's stored frame, with its
	// EXIF orientation carried over: a JPEG.
	keepStored bool
	metadata   []byte
}

// Size is the photo's upright width and height in pixels.
func (p *Photo) Size() (int, int) {
	if swapsAxes(p.orientation) {
		return p.srcH, p.srcW
	}
	return p.srcW, p.srcH
}

// At is the upright pixel at (x, y), premultiplied. A point outside the
// photo is the nearest pixel on its edge.
func (p *Photo) At(x, y int) color.RGBA {
	w, h := p.Size()
	x, y = min(max(x, 0), w-1), min(max(y, 0), h-1)
	sx, sy := fromUpright(p.orientation, p.srcW, p.srcH, x, y)
	return p.fetch(sx, sy)
}

// Sample reads the upright photo at a continuous point, bilinearly between
// the four pixels whose centers surround it, premultiplied, as R, G, B and A
// from 0 to 255. Pixel (x, y) covers [x, x+1) × [y, y+1), so a point at its
// center reads it alone. A point past the outermost centers reads the
// nearest pixels on the edge; a NaN point reads transparent.
func (p *Photo) Sample(x, y float64) [4]float64 {
	if math.IsNaN(x) || math.IsNaN(y) {
		return [4]float64{}
	}
	w, h := p.Size()
	px := min(max(x-0.5, 0), float64(w-1))
	py := min(max(y-0.5, 0), float64(h-1))
	x0, y0 := int(px), int(py)
	x1, y1 := min(x0+1, w-1), min(y0+1, h-1)
	tx, ty := px-float64(x0), py-float64(y0)
	var c [4]float64
	for _, q := range [4]struct {
		x, y int
		w    float64
	}{
		{x0, y0, (1 - tx) * (1 - ty)}, {x1, y0, tx * (1 - ty)},
		{x0, y1, (1 - tx) * ty}, {x1, y1, tx * ty},
	} {
		if q.w == 0 {
			continue
		}
		v := p.At(q.x, q.y)
		c[0] += float64(v.R) * q.w
		c[1] += float64(v.G) * q.w
		c[2] += float64(v.B) * q.w
		c[3] += float64(v.A) * q.w
	}
	return c
}

// Renderer draws an edited photo a rectangle at a time.
type Renderer interface {
	// Render fills dst.Rect, in the output's upright coordinates, with the
	// edited photo. The pipeline calls it once per band, in order, and a
	// rectangle never reaches outside the output.
	Render(dst *image.RGBA)
}

// Output is what an edit renders to.
type Output struct {
	// Width and Height are the output's upright size.
	Width, Height int
	// BandRows is how many rows, as stored, Render is asked for at once.
	// Zero is DefaultBandRows. A renderer that reads around each pixel asks
	// for more, so the margin it reads is shared by more rows.
	BandRows int
	Renderer Renderer
}

// DefaultBandRows is the band a renderer is asked for when its Output does
// not say.
const DefaultBandRows = 16

// PrepareFunc turns a decoded photo into the edit's output. An error stops
// the render before anything is written.
type PrepareFunc func(p *Photo) (Output, error)

// Decode reads the photo's orientation and metadata and decodes it once. The
// source is read from the start, more than once. name is the photo's file
// name, which names its metadata format. An image over photoutil's decode
// budget is photoutil.ErrImageTooLarge; one that does not decode is
// ErrUnsupportedImage.
func Decode(src io.ReadSeeker, name string) (*Photo, error) {
	format := photoutil.ImageFormatFromPath(name)
	if _, err := src.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}
	orientation := photoutil.GetOrientation(src, format)
	if orientation < 1 || orientation > 8 {
		orientation = 1
	}
	if _, err := src.Seek(0, io.SeekStart); err != nil {
		return nil, err
	}
	img, decoded, err := photoutil.DecodeImage(src)
	if errors.Is(err, photoutil.ErrImageTooLarge) {
		return nil, err
	}
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrUnsupportedImage, err)
	}
	b := img.Bounds()
	p := &Photo{
		fetch:       fetcher(img),
		orientation: orientation,
		srcW:        b.Dx(),
		srcH:        b.Dy(),
		outFormat:   "jpeg",
	}
	switch decoded {
	case "png":
		p.outFormat = "png"
	case "jpeg":
		p.keepStored = true
		if _, err := src.Seek(0, io.SeekStart); err != nil {
			return nil, err
		}
		if p.metadata, err = jpegMetadata(src); err != nil {
			return nil, err
		}
	}
	return p, nil
}

// EncodeParams encodes an edit's output.
type EncodeParams struct {
	// Ctx stops encoding when canceled. Nil never cancels.
	Ctx    context.Context
	Photo  *Photo
	Output Output
	// Dest receives the encoded photo.
	Dest io.Writer
}

// EncodeResult describes an encoded photo.
type EncodeResult struct {
	// Format is "jpeg" or "png".
	Format string
	// Width and Height are the encoded photo's size as stored, before any
	// EXIF orientation a JPEG carries over.
	Width, Height int
}

// Encode writes the output, a band of rows at a time: a PNG for a PNG, and a
// JPEG, in the source's stored frame with its metadata, for anything else.
func Encode(params EncodeParams) (EncodeResult, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return EncodeResult{}, err
		}
	}
	p, out := params.Photo, params.Output
	if out.Width < 1 || out.Height < 1 || out.Renderer == nil {
		return EncodeResult{}, errors.New("photorenderutil: empty output")
	}
	if err := encode(params.Ctx, params.Dest, p, out); err != nil {
		return EncodeResult{}, err
	}
	w, h := storedSize(p, out)
	return EncodeResult{Format: p.outFormat, Width: w, Height: h}, nil
}

// SaveParams renders an edit from a photo and finishes it.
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
	// Prepare turns the decoded photo into the edit's output.
	Prepare PrepareFunc
}

// SaveResult is where the edit landed.
type SaveResult struct {
	// Path is the photo itself after a save over it, or the new copy.
	Path string
}

// Save decodes the photo at Path, renders the edit Prepare makes of it, and
// streams it into photoeditutil's Save or SaveCopy. Saving over a photo the
// Quark can only write as a JPEG (a WebP, say) is
// photoeditutil.ErrFormatMismatch, and the copy is the way to keep that edit.
func Save(params SaveParams) (SaveResult, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return SaveResult{}, err
		}
	}
	f, err := params.FS.Open(params.Ctx, params.Path)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return SaveResult{}, photoeditutil.ErrNotFound
	}
	if err != nil {
		return SaveResult{}, err
	}
	defer func() { _ = f.Close() }()
	photo, err := Decode(f, params.Path)
	if err != nil {
		return SaveResult{}, err
	}
	out, err := params.Prepare(photo)
	if err != nil {
		return SaveResult{}, err
	}

	pr, pw := io.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		_, err := Encode(EncodeParams{Ctx: params.Ctx, Photo: photo, Output: out, Dest: pw})
		pw.CloseWithError(err)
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

// cspell:ignore photorenderutil photoretouchutil
