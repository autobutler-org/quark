package photos

import (
	"context"
	"fmt"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"math"
	"net/http"
)

// newMapper fixes g to a photo of upright size w × h.
func newMapper(g Geometry, w, h float64) *mapper {
	m := &mapper{
		w: w, h: h, r: math.Hypot(w, h) / 2,
		k:    -maxDistortion * g.Distortion,
		kv:   -maxVignette * g.Vignette,
		crop: 1,
	}
	if g.LensProfile != nil {
		m.lensDist = g.LensProfile.Distortion
		m.lensVig = g.LensProfile.Vignetting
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
func keystoneQuad(vertical, horizontal float64) []GeometryPoint {
	q := []GeometryPoint{{0, 0}, {1, 0}, {1, 1}, {0, 1}}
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
	if math.IsNaN(d) || math.Abs(d) < minHomographyDenominator {
		return -m.w - 1, -m.h - 1, 0
	}
	qx, qy := (hm[0]*x+hm[1]*y+hm[2])/d, (hm[3]*x+hm[4]*y+hm[5])/d
	f := m.distortionFactor(qx, qy)
	px, py := qx*f, qy*f
	gain = m.vignetteGain(px, py)
	return m.w/2 + px*m.r, m.h/2 + py*m.r, gain
}

func (m *mapper) distortionFactor(qx, qy float64) float64 {
	if ld := m.lensDist; ld != nil {
		r2 := (qx*qx + qy*qy) * ld.Scale * ld.Scale
		switch ld.Model {
		case LensDistortionModelPoly3:
			return 1 - ld.K1 + ld.K1*r2
		case LensDistortionModelPoly5:
			return 1 + ld.K1*r2 + ld.K2*r2*r2
		case LensDistortionModelPTLens:
			r := math.Sqrt(r2)
			return ld.A*r*r2 + ld.B*r2 + ld.C*r + (1 - ld.A - ld.B - ld.C)
		}
	}
	return 1 - m.k + m.k*(qx*qx+qy*qy)
}

func (m *mapper) vignetteGain(px, py float64) float64 {
	if lv := m.lensVig; lv != nil {
		r2 := (px*px + py*py) * lv.Scale * lv.Scale
		r4 := r2 * r2
		r6 := r4 * r2
		denom := 1 + lv.K1*r2 + lv.K2*r4 + lv.K3*r6
		if denom < minVignetteDenominator {
			denom = minVignetteDenominator
		}
		return 1 / denom
	}
	return 1 / (1 + m.kv*(px*px+py*py))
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
func convexQuad(q []GeometryPoint) bool {
	sign, area := 0.0, 0.0
	for i := range 4 {
		a, b, c := q[i], q[(i+1)%4], q[(i+2)%4]
		cross := (b.X-a.X)*(c.Y-b.Y) - (b.Y-a.Y)*(c.X-b.X)
		if math.IsNaN(cross) || math.Abs(cross) < minCornerCross || (sign != 0 && (cross > 0) != (sign > 0)) {
			return false
		}
		sign = cross
		area += a.X*b.Y - b.X*a.Y
	}
	return math.Abs(area)/2 >= minCornerArea
}

// isFullFrame reports whether four corners are the photo's own, which
// changes nothing.
func isFullFrame(q []GeometryPoint) bool {
	return len(q) == 4 && q[0] == GeometryPoint{0, 0} && q[1] == GeometryPoint{1, 0} && q[2] == GeometryPoint{1, 1} && q[3] == GeometryPoint{0, 1}
}

// geometryPreviewSide is the long side a preview asked for at maxSide is drawn at.
func geometryPreviewSide(maxSide int) int {
	if maxSide <= 0 {
		return DefaultPreviewSide
	}
	return min(maxSide, MaxPreviewSide)
}

// outputSize is the upright size of the corrected photo: the photo's own,
// less the clean crop.
func outputSize(p *LoadedPhoto, m *mapper) (int, int) {
	w, h := p.Size()
	return max(1, int(math.Round(float64(w)*m.crop))), max(1, int(math.Round(float64(h)*m.crop)))
}

// geometryPrepareFull is the photo corrected at its own size, less the clean crop,
// for a save.
func geometryPrepareFull(p *LoadedPhoto, g Geometry) Output {
	w, h := p.Size()
	m := newMapper(g, float64(w), float64(h))
	ow, oh := outputSize(p, m)
	return Output{Width: ow, Height: oh, Renderer: &warper{p: p, m: m, w: ow, h: oh, samples: 1}}
}

// geometryPreparePreview is the photo corrected at no more than side pixels on its
// long side. The mapping is the save's, on the full photo; each preview
// pixel averages a few samples of it, so a shrunk preview does not alias.
func geometryPreparePreview(p *LoadedPhoto, g Geometry, side int) Output {
	w, h := p.Size()
	m := newMapper(g, float64(w), float64(h))
	ow, oh := outputSize(p, m)
	pw, ph := ow, oh
	if long := max(ow, oh); long > side {
		pw = max(1, int(math.Round(float64(ow)*float64(side)/float64(long))))
		ph = max(1, int(math.Round(float64(oh)*float64(side)/float64(long))))
	}
	samples := min(maxSamples, max(1, int(math.Ceil(float64(ow)/float64(pw)))))
	return Output{Width: pw, Height: ph, Renderer: &warper{p: p, m: m, w: pw, h: ph, samples: samples}}
}

// Render fills dst, in the output's upright coordinates, with the corrected
// photo.
func (wp *warper) Render(dst *image.RGBA) {
	n := float64(wp.samples)
	weight := 1 / (n * n)
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		for x := dst.Rect.Min.X; x < dst.Rect.Max.X; x++ {
			var c [4]float64
			for j := range wp.samples {
				for i := range wp.samples {
					ox, oy := float64(x)+(float64(i)+0.5)/n, float64(y)+(float64(j)+0.5)/n
					fx, fy := wp.m.frame(ox, oy, wp.w, wp.h)
					ux, uy, gain := wp.m.source(fx, fy)
					s := wp.sample(ux, uy, gain)
					c[0] += s[0] * weight
					c[1] += s[1] * weight
					c[2] += s[2] * weight
					c[3] += s[3] * weight
				}
			}
			a := min(max(math.Round(c[3]), 0), 255)
			channel := func(v float64) uint8 { return uint8(min(max(math.Round(v), 0), a)) }
			dst.SetRGBA(x, y, color.RGBA{R: channel(c[0]), G: channel(c[1]), B: channel(c[2]), A: uint8(a)})
		}
	}
}

// sample reads the upright photo at a point bilinearly, premultiplied, and
// scales its color by gain. A point outside the photo is transparent, which
// a JPEG writes as black.
func (wp *warper) sample(x, y, gain float64) [4]float64 {
	w, h := wp.p.Size()
	if !(x >= 0 && y >= 0 && x <= float64(w) && y <= float64(h)) || math.IsNaN(gain) || math.IsInf(gain, 0) {
		return [4]float64{}
	}
	c := wp.p.Sample(x, y)
	return [4]float64{c[0] * gain, c[1] * gain, c[2] * gain, c[3]}
}

// ErrInvalidGeometry is a setting out of range, four corners that do not
// make a convex shape of some size, or a save with nothing to apply.
var ErrInvalidGeometry error = serverutil.NewHttpError(http.StatusBadRequest, "invalid photo geometry")

// GeometryPoint is a place in a photo as fractions of its upright width and height:
// (0, 0) is the top-left corner and (1, 1) the bottom-right.
type GeometryPoint struct {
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
	Corners []GeometryPoint `json:"corners,omitempty"`
	// Distortion corrects the lens: above 0 it removes barrel distortion
	// (straight lines bowing out), below 0 pincushion (bowing in).
	Distortion float64 `json:"distortion"`
	// Vignette corrects the lens's falloff: above 0 it brightens the corners,
	// below 0 it darkens them.
	Vignette float64 `json:"vignette"`
	// LensProfile, when set, applies automatic lensfun distortion and
	// vignetting models in place of the manual Distortion and Vignette sliders
	// (#4510).
	LensProfile *LensProfile `json:"lensProfile,omitempty"`
	// CropToClean crops the result to the largest rectangle, in the photo's
	// own proportions and centered, that has no empty area in it.
	CropToClean bool `json:"cropToClean"`
}

// IsIdentity reports whether g leaves the photo as it is. A crop alone has
// nothing to crop.
func (g Geometry) IsIdentity() bool {
	if g.Distortion != 0 || g.Vignette != 0 || !g.LensProfile.IsIdentity() {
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
	if err := g.LensProfile.Validate(); err != nil {
		return err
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

// MaxPreviewSide bounds a preview's long side, and so what one costs.

// PreviewGeometryParams draws a small corrected copy of a photo.
type PreviewGeometryParams struct {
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

// PreviewGeometryResult describes a preview.
type PreviewGeometryResult struct {
	// Width and Height are the preview's upright size.
	Width, Height int
}

// Preview decodes the photo and writes it corrected, upright and no larger
// than MaxSide, as a JPEG with no metadata. It is the save's mapping drawn
// at a smaller size. A geometry that changes nothing draws the photo as it
// is, for the editor to start from.
func PreviewGeometry(params PreviewGeometryParams) (PreviewGeometryResult, error) {
	if err := params.Geometry.Validate(); err != nil {
		return PreviewGeometryResult{}, err
	}
	photo, err := Decode(params.Source, params.Name)
	if err != nil {
		return PreviewGeometryResult{}, err
	}
	out := geometryPreparePreview(photo, params.Geometry, geometryPreviewSide(params.MaxSide))
	img := image.NewRGBA(image.Rect(0, 0, out.Width, out.Height))
	out.Renderer.Render(img)
	if err := jpeg.Encode(params.Dest, img, &jpeg.Options{Quality: previewQuality}); err != nil {
		return PreviewGeometryResult{}, err
	}
	return PreviewGeometryResult{Width: out.Width, Height: out.Height}, nil
}

// SaveGeometryParams renders a geometry edit and finishes it.
type SaveGeometryParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears about the file written. Nil publishes nothing.
	Bus *eventbus.Bus
	// Queries, when set, updates photo_hashes on replace edits (#3701).
	Queries db.Querier
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Store finishes the edit and keeps the original.
	Store *EditStore
	// Path is the photo's path on FS.
	Path string
	// AsCopy writes the result as a new photo instead of over this one.
	AsCopy bool
	// DestDir is, with AsCopy, the folder the copy goes to. Empty is the
	// photo's own.
	DestDir  string
	Geometry Geometry
}

// SaveGeometryResult is where the edit landed.

// Path is the photo itself after a save over it, or the new copy.

// Save renders the correction from the photo at Path, at full size, and
// finishes the edit through photorenderutil.SaveRendered: over the photo, keeping
// its original, or as a copy. A geometry that changes nothing is
// ErrInvalidGeometry.
func SaveGeometry(params SaveGeometryParams) (string,

	error) {
	if err := params.Geometry.Validate(); err != nil {
		return "", err
	}
	if params.Geometry.IsIdentity() {
		return "", errNothingGeometryToApply
	}
	saved, err := SaveRendered(SaveRenderedParams{
		Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Queries: params.Queries, Serial: params.Serial,
		Store: params.Store, Path: params.Path, AsCopy: params.AsCopy, DestDir: params.DestDir,
		Prepare: func(p *LoadedPhoto) (Output, error) {
			return geometryPrepareFull(p, params.Geometry), nil
		},
	})
	if err != nil {
		return "", err
	}
	return saved.Path, nil
}

// errNothingGeometryToApply is a save whose geometry changes nothing.
var errNothingGeometryToApply = fmt.Errorf("%w: nothing to apply", ErrInvalidGeometry)

// The strength of each slider at its end. They are part of the edit's
// meaning: docs/architecture/photo-edits.md writes the same numbers, and the
// vectors in testdata/geometry_vectors.json pin them.
const (
	// maxKeystone is how far, as a fraction of the photo's width or height,
	// a keystone slider at its end draws one edge in toward the middle.
	maxKeystone = 0.35
	// maxDistortion is the lens coefficient a distortion slider reaches.
	maxDistortion = 0.2
	// maxVignette is the falloff coefficient a vignette slider reaches. At 1
	// a corner is brightened twice over.
	maxVignette = 0.5
)

// minCornerArea is the smallest share of the photo four corners may enclose.
const minCornerArea = 0.01

// minCornerCross is the smallest cross product (twice the triangle area) at
// any vertex of four corners, rejecting near-collinear shapes whose
// homography is singular.
const minCornerCross = 1e-4

// minHomographyDenominator is the smallest projective denominator accepted
// before a point is treated as outside the photo.
const minHomographyDenominator = 1e-12

// minCropScale is the smallest crop the clean rectangle may shrink to, as a
// share of the photo's width.
const minCropScale = 0.05

// cropEdgeSamples is how many points along each edge of a candidate crop are
// checked for falling outside the photo.
const cropEdgeSamples = 64

// cropIterations is how many halvings the search for the clean crop runs:
// far below a pixel on any photo.
const cropIterations = 40

// maxSamples bounds how many samples a side a preview pixel averages,
// so a preview of a large photo costs a bounded multiple of its own size.
const maxSamples = 4

// mapper is a Geometry fixed to one photo's upright size. It maps a point of
// the corrected photo to the point of the source it is drawn from.
type mapper struct {
	// w and h are the photo's upright size in pixels, r half its diagonal.
	// Points are normalized by r around the center, so a corner is at
	// radius 1 whatever the photo's shape.
	w, h, r float64
	// homography maps a normalized point of the corrected frame to the
	// lens-corrected photo.
	homography [9]float64
	// k is the manual lens distortion coefficient, kv the manual vignette's.
	k, kv float64
	// lensDist and lensVig override k and kv when a lensfun profile is active.
	lensDist *LensDistortion
	lensVig  *LensVignetting
	// crop is the share of the frame the output keeps, centered.
	crop float64
}

// warper renders the corrected photo a rectangle at a time, at any size: the
// photo's own for a save, smaller for a preview.
type warper struct {
	p *LoadedPhoto
	m *mapper
	// w and h are the output's upright size.
	w, h int
	// samples is how many samples a side each output pixel averages: 1 at
	// full size, more when a preview shrinks the photo.
	samples int
}
