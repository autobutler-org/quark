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
	// halo is how far outside a pixel the effect reads to set it.
	halo int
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
	// buf and scratch are reused from one band to the next.
	buf, scratch []byte
}
