package photogeometryutil

import (
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
)

// errNothingToApply is a save whose geometry changes nothing.
var errNothingToApply = fmt.Errorf("%w: nothing to apply", ErrInvalidGeometry)

// The strength of each slider at its end. They are part of the edit's
// meaning: docs/architecture/photo-edits.md writes the same numbers, and the
// vectors in testdata/vectors.json pin them.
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

// previewQuality is the JPEG quality of a preview.
const previewQuality = 85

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
	// k is the lens distortion coefficient, kv the vignette's.
	k, kv float64
	// crop is the share of the frame the output keeps, centered.
	crop float64
}

// warper renders the corrected photo a rectangle at a time, at any size: the
// photo's own for a save, smaller for a preview.
type warper struct {
	p *photorenderutil.Photo
	m *mapper
	// w and h are the output's upright size.
	w, h int
	// samples is how many samples a side each output pixel averages: 1 at
	// full size, more when a preview shrinks the photo.
	samples int
}
