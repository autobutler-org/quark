package photorenderutil

import (
	"bufio"
	"context"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
)

// storedSize is the output's size as stored: turned back to the source's
// frame when a JPEG keeps its EXIF orientation.
func storedSize(p *Photo, out Output) (int, int) {
	if p.keepStored && swapsAxes(p.orientation) {
		return out.Height, out.Width
	}
	return out.Width, out.Height
}

// encode writes the output to w, a band of rows at a time.
func encode(ctx context.Context, w io.Writer, p *Photo, out Output) error {
	if ctx != nil {
		w = ctxWriter{ctx: ctx, w: w}
	}
	sw, sh := storedSize(p, out)
	rows := out.BandRows
	if rows < 1 {
		rows = DefaultBandRows
	}
	rows = min(rows, sh)
	img := &bandImage{
		ctx:     ctx,
		p:       p,
		out:     out,
		rows:    rows,
		bounds:  image.Rect(0, 0, sw, sh),
		band:    image.NewRGBA(image.Rect(0, 0, sw, rows)),
		upright: image.NewRGBA(image.Rect(0, 0, sw, rows)),
	}
	img.band.Rect = image.Rectangle{}
	var err error
	if p.outFormat == "png" {
		err = png.Encode(w, img)
	} else {
		bw := bufio.NewWriter(w)
		if err = jpeg.Encode(spliceAfterSOI(bw, p.metadata), img, &jpeg.Options{Quality: jpegQuality}); err == nil {
			err = bw.Flush()
		}
	}
	if err != nil {
		return err
	}
	if ctx != nil {
		return ctx.Err()
	}
	return nil
}

// renderBand renders the stored rows y0 to y1. Upright, the renderer draws
// straight into the band; otherwise it draws the rectangle of the upright
// output the band covers, which is turned into the stored frame.
func (b *bandImage) renderBand(y0, y1 int) {
	sw, sh := b.bounds.Dx(), b.bounds.Dy()
	b.band.Rect = image.Rect(0, y0, sw, y1)
	if b.ctx != nil && b.ctx.Err() != nil {
		return
	}
	orientation := 1
	if b.p.keepStored {
		orientation = b.p.orientation
	}
	if orientation == 1 {
		b.out.Renderer.Render(b.band)
		return
	}
	ax, ay := toUpright(orientation, sw, sh, 0, y0)
	bx, by := toUpright(orientation, sw, sh, sw-1, y1-1)
	r := image.Rect(min(ax, bx), min(ay, by), max(ax, bx)+1, max(ay, by)+1)
	b.upright.Rect = r
	b.upright.Stride = 4 * r.Dx()
	b.upright.Pix = b.upright.Pix[:cap(b.upright.Pix)][:4*r.Dx()*r.Dy()]
	b.out.Renderer.Render(b.upright)
	for y := y0; y < y1; y++ {
		for x := range sw {
			ux, uy := toUpright(orientation, sw, sh, x, y)
			b.band.SetRGBA(x, y, b.upright.RGBAAt(ux, uy))
		}
	}
}

// fetcher reads pixels straight from the decoded types that are common, and
// through At from the rest. Coordinates count from the image's origin.
func fetcher(img image.Image) fetchFunc {
	origin := img.Bounds().Min
	switch src := img.(type) {
	case *image.YCbCr:
		return func(x, y int) color.RGBA {
			c := src.YCbCrAt(origin.X+x, origin.Y+y)
			r, g, b := color.YCbCrToRGB(c.Y, c.Cb, c.Cr)
			return color.RGBA{R: r, G: g, B: b, A: 255}
		}
	case *image.RGBA:
		return func(x, y int) color.RGBA {
			return src.RGBAAt(origin.X+x, origin.Y+y)
		}
	case *image.Gray:
		return func(x, y int) color.RGBA {
			v := src.GrayAt(origin.X+x, origin.Y+y).Y
			return color.RGBA{R: v, G: v, B: v, A: 255}
		}
	}
	return func(x, y int) color.RGBA {
		return color.RGBAModel.Convert(img.At(origin.X+x, origin.Y+y)).(color.RGBA)
	}
}

// swapsAxes reports whether an EXIF orientation turns the photo a quarter.
func swapsAxes(orientation int) bool {
	return orientation >= 5 && orientation <= 8
}

// toUpright maps pixel (x, y) of a w × h image as stored to the pixel its
// EXIF orientation shows it at. http://sylvana.net/jpegcrop/exif_orientation.html
func toUpright(orientation, w, h, x, y int) (int, int) {
	switch orientation {
	case 2:
		return w - 1 - x, y
	case 3:
		return w - 1 - x, h - 1 - y
	case 4:
		return x, h - 1 - y
	case 5:
		return y, x
	case 6:
		return h - 1 - y, x
	case 7:
		return h - 1 - y, w - 1 - x
	case 8:
		return y, w - 1 - x
	}
	return x, y
}

// fromUpright is toUpright's inverse, for a w × h image as stored.
func fromUpright(orientation, w, h, ux, uy int) (int, int) {
	switch orientation {
	case 2:
		return w - 1 - ux, uy
	case 3:
		return w - 1 - ux, h - 1 - uy
	case 4:
		return ux, h - 1 - uy
	case 5:
		return uy, ux
	case 6:
		return uy, h - 1 - ux
	case 7:
		return w - 1 - uy, h - 1 - ux
	case 8:
		return w - 1 - uy, ux
	}
	return ux, uy
}

// cspell:ignore photorenderutil photoretouchutil
