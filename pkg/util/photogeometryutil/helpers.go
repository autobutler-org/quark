package photogeometryutil

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"math"

	"github.com/autobutler-org/quark/pkg/util/photoutil"
)

// newMapper fixes g to a photo of upright size w × h.
func newMapper(g Geometry, w, h float64) *mapper {
	m := &mapper{
		w: w, h: h, r: math.Hypot(w, h) / 2,
		k:    -maxDistortion * g.Distortion,
		kv:   -maxVignette * g.Vignette,
		crop: 1,
	}
	quad := g.Corners
	if len(quad) != 4 {
		quad = keystoneQuad(g.Vertical, g.Horizontal)
	}
	a, b := w/2/m.r, h/2/m.r
	frame := [4][2]float64{{-a, -b}, {a, -b}, {a, b}, {-a, b}}
	var to [4][2]float64
	for i, p := range quad {
		to[i] = [2]float64{(p.X*w - w/2) / m.r, (p.Y*h - h/2) / m.r}
	}
	m.homography = solveHomography(frame, to)
	if g.CropToClean {
		m.crop = m.cleanCrop()
	}
	return m
}

// keystoneQuad is the part of the photo, as four corners, that the keystone
// sliders stretch to fill the frame. Each slider draws one edge in toward
// the middle, so the result never reaches outside the photo.
func keystoneQuad(vertical, horizontal float64) []Point {
	q := []Point{{0, 0}, {1, 0}, {1, 1}, {0, 1}}
	pull := func(i int, alongX bool, t float64) {
		if alongX {
			q[i].X = 0.5 + (q[i].X-0.5)*(1-t)
		} else {
			q[i].Y = 0.5 + (q[i].Y-0.5)*(1-t)
		}
	}
	if t := maxKeystone * math.Abs(vertical); vertical > 0 {
		pull(0, true, t)
		pull(1, true, t)
	} else if vertical < 0 {
		pull(2, true, t)
		pull(3, true, t)
	}
	if t := maxKeystone * math.Abs(horizontal); horizontal > 0 {
		pull(1, false, t)
		pull(2, false, t)
	} else if horizontal < 0 {
		pull(0, false, t)
		pull(3, false, t)
	}
	return q
}

// solveHomography finds the projective transform taking each from[i] to
// to[i], by Gaussian elimination on the eight equations the four pairs give.
func solveHomography(from, to [4][2]float64) [9]float64 {
	var a [8][9]float64
	for i := range 4 {
		x, y, u, v := from[i][0], from[i][1], to[i][0], to[i][1]
		a[2*i] = [9]float64{x, y, 1, 0, 0, 0, -x * u, -y * u, u}
		a[2*i+1] = [9]float64{0, 0, 0, x, y, 1, -x * v, -y * v, v}
	}
	for col := range 8 {
		pivot := col
		for row := col + 1; row < 8; row++ {
			if math.Abs(a[row][col]) > math.Abs(a[pivot][col]) {
				pivot = row
			}
		}
		a[col], a[pivot] = a[pivot], a[col]
		if a[col][col] == 0 {
			// Validate refuses a degenerate shape; this keeps a bad one
			// from dividing by zero.
			return [9]float64{1, 0, 0, 0, 1, 0, 0, 0, 1}
		}
		for row := range 8 {
			if row == col {
				continue
			}
			f := a[row][col] / a[col][col]
			for k := col; k < 9; k++ {
				a[row][k] -= f * a[col][k]
			}
		}
	}
	var hm [9]float64
	for i := range 8 {
		hm[i] = a[i][8] / a[i][i]
	}
	hm[8] = 1
	return hm
}

// source maps a point of the uncropped corrected frame, in upright pixels,
// to the upright source pixel it is drawn from, and the gain that corrects
// that pixel's vignetting.
func (m *mapper) source(fx, fy float64) (sx, sy, gain float64) {
	x, y := (fx-m.w/2)/m.r, (fy-m.h/2)/m.r
	hm := &m.homography
	d := hm[6]*x + hm[7]*y + hm[8]
	qx, qy := (hm[0]*x+hm[1]*y+hm[2])/d, (hm[3]*x+hm[4]*y+hm[5])/d
	f := 1 - m.k + m.k*(qx*qx+qy*qy)
	px, py := qx*f, qy*f
	gain = 1 / (1 + m.kv*(px*px+py*py))
	return m.w/2 + px*m.r, m.h/2 + py*m.r, gain
}

// sourceFraction is source in fractions of the photo's width and height,
// which is how the test vectors shared with the Flutter preview are written.
func (m *mapper) sourceFraction(fx, fy float64) (sx, sy, gain float64) {
	sx, sy, gain = m.source(fx*m.w, fy*m.h)
	return sx / m.w, sy / m.h, gain
}

// frame maps a point of the output, in upright pixels of an output w × h,
// to the uncropped frame.
func (m *mapper) frame(ox, oy float64, w, h int) (float64, float64) {
	return m.w/2 + (ox-float64(w)/2)*m.crop*m.w/float64(w),
		m.h/2 + (oy-float64(h)/2)*m.crop*m.h/float64(h)
}

// inside reports whether a frame point draws from inside the photo.
func (m *mapper) inside(fx, fy float64) bool {
	sx, sy, _ := m.source(fx, fy)
	const eps = 1e-6
	return sx >= -eps*m.w && sx <= m.w*(1+eps) && sy >= -eps*m.h && sy <= m.h*(1+eps)
}

// cleanCrop finds the largest centered crop, in the photo's proportions,
// whose every point draws from inside the photo. It checks the crop's edges:
// the corrections are smooth enough that an empty area always reaches one.
func (m *mapper) cleanCrop() float64 {
	clean := func(s float64) bool {
		hw, hh := m.w*s/2, m.h*s/2
		for i := 0; i <= cropEdgeSamples; i++ {
			t := -1 + 2*float64(i)/cropEdgeSamples
			cx, cy := m.w/2, m.h/2
			if !m.inside(cx+t*hw, cy-hh) || !m.inside(cx+t*hw, cy+hh) ||
				!m.inside(cx-hw, cy+t*hh) || !m.inside(cx+hw, cy+t*hh) {
				return false
			}
		}
		return true
	}
	if clean(1) {
		return 1
	}
	lo, hi := minCropScale, 1.0
	for range cropIterations {
		mid := (lo + hi) / 2
		if clean(mid) {
			lo = mid
		} else {
			hi = mid
		}
	}
	return lo
}

// convexQuad reports whether four points, in order, make a convex shape
// enclosing at least minCornerArea of the photo.
func convexQuad(q []Point) bool {
	sign, area := 0.0, 0.0
	for i := range 4 {
		a, b, c := q[i], q[(i+1)%4], q[(i+2)%4]
		cross := (b.X-a.X)*(c.Y-b.Y) - (b.Y-a.Y)*(c.X-b.X)
		if cross == 0 || (sign != 0 && (cross > 0) != (sign > 0)) {
			return false
		}
		sign = cross
		area += a.X*b.Y - b.X*a.Y
	}
	return math.Abs(area)/2 >= minCornerArea
}

// prepare reads the photo's orientation and metadata and decodes it.
func prepare(src io.ReadSeeker, name string, g Geometry) (*renderer, error) {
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
	r := &renderer{
		fetch:       fetcher(img),
		orientation: orientation,
		srcW:        b.Dx(),
		srcH:        b.Dy(),
		outFormat:   "jpeg",
	}
	if decoded == "png" {
		r.outFormat = "png"
	}
	if decoded == "jpeg" {
		r.keepStored = true
		if _, err := src.Seek(0, io.SeekStart); err != nil {
			return nil, err
		}
		if r.metadata, err = jpegMetadata(src); err != nil {
			return nil, err
		}
	}
	upW, upH := r.srcW, r.srcH
	if swapsAxes(orientation) {
		upW, upH = upH, upW
	}
	r.m = newMapper(g, float64(upW), float64(upH))
	r.outW = max(1, int(math.Round(float64(upW)*r.m.crop)))
	r.outH = max(1, int(math.Round(float64(upH)*r.m.crop)))
	return r, nil
}

// outSize is the output's size as stored.
func (r *renderer) outSize() (int, int) {
	if r.keepStored && swapsAxes(r.orientation) {
		return r.outH, r.outW
	}
	return r.outW, r.outH
}

// encode writes the corrected photo to w, a band of rows at a time.
func (r *renderer) encode(w io.Writer) error {
	ow, oh := r.outSize()
	img := &bandImage{
		r:      r,
		bounds: image.Rect(0, 0, ow, oh),
		band:   image.NewRGBA(image.Rect(0, 0, ow, bandRows)),
	}
	img.band.Rect = image.Rectangle{}
	if r.outFormat == "png" {
		return png.Encode(w, img)
	}
	bw := bufio.NewWriter(w)
	if err := jpeg.Encode(spliceAfterSOI(bw, r.metadata), img, &jpeg.Options{Quality: jpegQuality}); err != nil {
		return err
	}
	return bw.Flush()
}

// renderBand fills the rows dst covers of an output w × h, as stored.
func (r *renderer) renderBand(dst *image.RGBA, w, h int) {
	sw, sh := float64(r.srcW), float64(r.srcH)
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		for x := range w {
			ox, oy := float64(x)+0.5, float64(y)+0.5
			if r.keepStored {
				ox, oy = toUpright(r.orientation, float64(w), float64(h), ox, oy)
			}
			fx, fy := r.m.frame(ox, oy, r.outW, r.outH)
			ux, uy, gain := r.m.source(fx, fy)
			sx, sy := fromUpright(r.orientation, sw, sh, ux, uy)
			dst.SetRGBA(x, y, r.sample(sx, sy, gain))
		}
	}
}

// sample reads the stored source at a point bilinearly, and scales its
// color by gain. A point outside the source is transparent, which a JPEG
// writes as black.
func (r *renderer) sample(x, y, gain float64) color.RGBA {
	if x < 0 || y < 0 || x > float64(r.srcW) || y > float64(r.srcH) {
		return color.RGBA{}
	}
	px := min(max(x-0.5, 0), float64(r.srcW-1))
	py := min(max(y-0.5, 0), float64(r.srcH-1))
	x0, y0 := int(px), int(py)
	x1, y1 := min(x0+1, r.srcW-1), min(y0+1, r.srcH-1)
	tx, ty := px-float64(x0), py-float64(y0)
	var c [4]float64
	for _, p := range [4]struct {
		x, y int
		w    float64
	}{
		{x0, y0, (1 - tx) * (1 - ty)}, {x1, y0, tx * (1 - ty)},
		{x0, y1, (1 - tx) * ty}, {x1, y1, tx * ty},
	} {
		if p.w == 0 {
			continue
		}
		cr, cg, cb, ca := r.fetch(p.x, p.y)
		c[0] += cr * p.w
		c[1] += cg * p.w
		c[2] += cb * p.w
		c[3] += ca * p.w
	}
	a := min(math.Round(c[3]), 255)
	channel := func(v float64) uint8 { return uint8(min(math.Round(v*gain), a)) }
	return color.RGBA{R: channel(c[0]), G: channel(c[1]), B: channel(c[2]), A: uint8(a)}
}

// fetcher reads pixels straight from the decoded types that are common, and
// through At from the rest. Coordinates count from the image's origin.
func fetcher(img image.Image) fetchFunc {
	origin := img.Bounds().Min
	switch src := img.(type) {
	case *image.YCbCr:
		return func(x, y int) (float64, float64, float64, float64) {
			c := src.YCbCrAt(origin.X+x, origin.Y+y)
			r, g, b := color.YCbCrToRGB(c.Y, c.Cb, c.Cr)
			return float64(r), float64(g), float64(b), 255
		}
	case *image.RGBA:
		return func(x, y int) (float64, float64, float64, float64) {
			i := src.PixOffset(origin.X+x, origin.Y+y)
			p := src.Pix[i : i+4 : i+4]
			return float64(p[0]), float64(p[1]), float64(p[2]), float64(p[3])
		}
	case *image.NRGBA:
		return func(x, y int) (float64, float64, float64, float64) {
			i := src.PixOffset(origin.X+x, origin.Y+y)
			p := src.Pix[i : i+4 : i+4]
			a := float64(p[3]) / 255
			return float64(p[0]) * a, float64(p[1]) * a, float64(p[2]) * a, float64(p[3])
		}
	case *image.Gray:
		return func(x, y int) (float64, float64, float64, float64) {
			v := float64(src.GrayAt(origin.X+x, origin.Y+y).Y)
			return v, v, v, 255
		}
	}
	return func(x, y int) (float64, float64, float64, float64) {
		r, g, b, a := img.At(origin.X+x, origin.Y+y).RGBA()
		return float64(r >> 8), float64(g >> 8), float64(b >> 8), float64(a >> 8)
	}
}

// swapsAxes reports whether an EXIF orientation turns the photo a quarter.
func swapsAxes(orientation int) bool {
	return orientation >= 5 && orientation <= 8
}

// toUpright maps a continuous point of a w × h image as stored to where its
// EXIF orientation shows it. http://sylvana.net/jpegcrop/exif_orientation.html
func toUpright(orientation int, w, h, x, y float64) (float64, float64) {
	switch orientation {
	case 2:
		return w - x, y
	case 3:
		return w - x, h - y
	case 4:
		return x, h - y
	case 5:
		return y, x
	case 6:
		return h - y, x
	case 7:
		return h - y, w - x
	case 8:
		return y, w - x
	}
	return x, y
}

// fromUpright is toUpright's inverse, for a w × h image as stored.
func fromUpright(orientation int, w, h, ux, uy float64) (float64, float64) {
	switch orientation {
	case 2:
		return w - ux, uy
	case 3:
		return w - ux, h - uy
	case 4:
		return ux, h - uy
	case 5:
		return uy, ux
	case 6:
		return uy, h - ux
	case 7:
		return w - uy, h - ux
	case 8:
		return w - uy, ux
	}
	return ux, uy
}

// jpegMetadata reads the segments of a JPEG worth keeping on its corrected
// version: JFIF, EXIF, the ICC color profile, and comments. XMP is left out,
// because a motion photo's XMP points at a video the new file does not
// carry, and so are the multi-picture index and Adobe's color transform,
// which describe the old encoding. It reads up to the first scan, and keeps
// at most maxMetadataBytes.
func jpegMetadata(r io.Reader) ([]byte, error) {
	br := bufio.NewReader(r)
	var soi [2]byte
	if _, err := io.ReadFull(br, soi[:]); err != nil || soi != [2]byte{0xff, 0xd8} {
		return nil, nil
	}
	var out bytes.Buffer
	for {
		b, err := br.ReadByte()
		if err != nil {
			return out.Bytes(), nil
		}
		if b != 0xff {
			continue
		}
		marker, err := br.ReadByte()
		for err == nil && marker == 0xff {
			marker, err = br.ReadByte()
		}
		if err != nil || marker == 0xda || marker == 0xd9 {
			return out.Bytes(), nil
		}
		if marker == 0x01 || (marker >= 0xd0 && marker <= 0xd8) {
			continue
		}
		var lenBuf [2]byte
		if _, err := io.ReadFull(br, lenBuf[:]); err != nil {
			return out.Bytes(), nil
		}
		n := int(binary.BigEndian.Uint16(lenBuf[:])) - 2
		if n < 0 {
			return out.Bytes(), nil
		}
		payload := make([]byte, n)
		if _, err := io.ReadFull(br, payload); err != nil {
			return out.Bytes(), nil
		}
		if keepSegment(marker, payload) && out.Len()+n+4 <= maxMetadataBytes {
			out.Write([]byte{0xff, marker})
			out.Write(lenBuf[:])
			out.Write(payload)
		}
	}
}

// keepSegment reports whether a JPEG segment is metadata the corrected photo
// keeps.
func keepSegment(marker byte, payload []byte) bool {
	switch marker {
	case 0xe0:
		return bytes.HasPrefix(payload, []byte("JFIF\x00"))
	case 0xe1:
		return bytes.HasPrefix(payload, []byte("Exif\x00\x00"))
	case 0xe2:
		return bytes.HasPrefix(payload, []byte("ICC_PROFILE\x00"))
	case 0xfe:
		return true
	}
	return false
}

// spliceAfterSOI passes the first two bytes written, a JPEG's SOI marker,
// through to w, then writes insert, then everything else.
func spliceAfterSOI(w io.Writer, insert []byte) io.Writer {
	seen := 0
	return writerFunc(func(p []byte) (int, error) {
		if seen >= 2 || len(insert) == 0 {
			seen += len(p)
			return w.Write(p)
		}
		head := min(2-seen, len(p))
		if _, err := w.Write(p[:head]); err != nil {
			return 0, err
		}
		seen += head
		if seen == 2 {
			if _, err := w.Write(insert); err != nil {
				return head, err
			}
		}
		n, err := w.Write(p[head:])
		seen += n
		return head + n, err
	})
}
