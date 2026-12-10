package photoretouchutil

import (
	"context"
	"image"

	"github.com/autobutler-org/quark/pkg/util/photorenderutil"
)

// The blur's and the pixelation's floor and ceiling, as shares of the
// photo's long side and of the region's short side. A blur whose standard
// deviation is an eighth of a region's short side, or a block a sixth of it,
// leaves a face or a line of text drawn around closely as a smear of color.
// The quark_widgets PhotoRetouchRenderer uses the same numbers.
const (
	minBlurSigma       = 0.004
	maxBlurSigma       = 0.03
	blurRegionDivisor  = 8
	minBlockShare      = 0.008
	maxBlockShare      = 0.06
	blockRegionDivisor = 6
	// strengthRange is how far above its floor strength 1 takes an effect:
	// strength s multiplies the floor by 1 + strengthRange × s.
	strengthRange = 3
)

// The red-eye threshold: a pixel is red-dominant when its red is above
// redEyeMinRed and more than redEyeRatioNum / redEyeRatioDen (1.5) times
// both its green and its blue. A pupil lit by a flash is well past both; the
// floor keeps dark, noisy pixels whose red only wins by a few levels as they
// are. The ratio is a fraction so Go and Dart compare whole numbers alike.
// The quark_widgets PhotoRetouchRenderer uses the same numbers.
const (
	redEyeMinRed   = 60
	redEyeRatioNum = 3
	redEyeRatioDen = 2
)

// A heal matches its patch's color to the ring of pixels just outside its
// brush: those farther than the brush's radius from the stroke's path and
// nearer than the radius plus healRingShare of it, and at least healRingMin
// pixels. The quark_widgets PhotoRetouchRenderer uses the same numbers.
const (
	healRingMin   = 2
	healRingShare = 0.5
	// ringMark and ringCovered are the non-zero states in ringMask's single
	// reusable byte buffer (0 = unset, ringMark = in ring, ringCovered =
	// covered by the brush).
	ringMark    byte = 1
	ringCovered byte = 2
)

// healStatRows bounds the rows of the ring a heal reads at a time to work out
// its color shift, so a long stroke over a large photo is summed band by band.
// A var so a test can make the bands small.
var healStatRows = 256

// blurPasses is how many box blurs make up the Gaussian blur.
const blurPasses = 3

// maxBandRows bounds the band a retouch asks the pipeline for, and so the
// memory one band costs.
const maxBandRows = 512

// maxWorkingPixels bounds the RGBA working buffer a retouch may allocate
// (16M pixels = 64 MiB): big enough to hold a band plus its halo at 64 MP or
// to cache overlapping regions across a 12-16 MP photo, while preventing a
// deep stack of overlapping blurs on a 64 MP photo from allocating full-frame
// working and scratch buffers.
var maxWorkingPixels int64 = 16 << 20

// op is one region fixed to a photo's size: what it covers and how to apply
// it.
type op struct {
	// bounds is the region's bounding box in pixels, inside the photo.
	bounds image.Rectangle
	// inside reports whether the pixel at (x, y) is in the region.
	inside func(x, y int) bool
	// halo is how far outside a pixel the effect reads to set it, from the
	// buffer it applies to. A clone reads its source elsewhere (offset).
	halo int
	// offset is, for a clone, how far from each pixel the source it copies
	// lies. The source comes from retoucher.source, not from the buffer, so
	// it adds nothing to halo however far away it is.
	offset image.Point
	// sourceArea is, for a clone, the bounding box inside the photo that its
	// stroke copies from. Empty for non-clones or off-photo clones.
	sourceArea image.Rectangle
	// ringArea is, for a heal, the bounding box of pixels whose centers can
	// lie in its ring and whose offset source also lies in the photo.
	ringArea image.Rectangle
	// ringSourceArea is ringArea shifted by offset, inside the photo.
	ringSourceArea image.Rectangle
	// prime, when set, works out what the op needs from outside any one band
	// (a heal's color shift) before the first band renders, with the ops
	// before it already primed. It reports false when canceled.
	prime func() bool
	// apply sets the pixels of target, inside the region, in buf. buf holds
	// target and whatever margin around it fits the working budget. scratch is
	// bytes the effect may reuse from one call to the next.
	apply func(ctx context.Context, buf *image.RGBA, target image.Rectangle, scratch *[]byte)
}

// retoucher renders a retouch edit a rectangle at a time.
type retoucher struct {
	ctx        context.Context
	photo      *photorenderutil.Photo
	w, h       int
	ops        []op
	dirty      image.Rectangle
	fullNeed   image.Rectangle
	hasOverlap bool
	// cached holds fullNeed rendered once when overlapping ops fit inside
	// maxWorkingPixels, so each band copies from it instead of re-running
	// the overlapping blur chain.
	cached *image.RGBA
	// buf, scratch and srcBuf are reused from one band to the next.
	buf, scratch, srcBuf []byte
	// validRect is the rectangle in the current render buffer over which all
	// earlier ops have been applied, so a clone whose source lies inside it
	// can read from the buffer directly without recursing into source.
	validRect image.Rectangle
	// sourceDepth tracks nested calls into source so uncached clones never
	// recurse past depth 1.
	sourceDepth int
	// sourceTruncated records whether a nested call to source fell back to the
	// raw photo due to sourceDepth > 0, so the outer call skips caching the
	// degraded buffer in sources.
	sourceTruncated bool
	// sources holds, by op, the whole source area of a clone rendered as the
	// ops before it leave it, while sourcePixels stays within
	// maxSourcePixels.
	sources      []*image.RGBA
	sourcePixels int64
	// primed is set once every op's prime has run.
	primed bool
}

// maxSourcePixels bounds the clone sources a retoucher keeps from one band to
// the next. A source past it is rendered again for each band that needs it.
var maxSourcePixels = maxWorkingPixels / 4

// stroke is a clone's path and brush fixed to a photo's size, in pixels.
type stroke struct {
	xs, ys []float64
	// radius is the brush's; inside core, the weight is the full opacity.
	radius, core float64
	opacity      float64
}
