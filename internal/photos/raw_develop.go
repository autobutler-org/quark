package photos

// cspell:ignore maxval dcraw libraw unclipped reinhard desaturation scanline midtones accum srgb precomputes

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"io"
	"log/slog"
	"math"
	"net/http"
	"path"
	"strconv"
	"strings"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/bep/imagemeta"
)

const (
	// MinRawExposure and MaxRawExposure bound exposure adjustment in EV stops.
	MinRawExposure = -2.0
	MaxRawExposure = 2.0
	// MinRawWarmth and MaxRawWarmth bound the cool-to-warm white balance slider.
	MinRawWarmth = -1.0
	MaxRawWarmth = 1.0
	// MinRawTint and MaxRawTint bound the green-to-magenta white balance slider.
	MinRawTint = -1.0
	MaxRawTint = 1.0
	// MinRawHighlights and MaxRawHighlights bound highlight recovery strength.
	MinRawHighlights = 0.0
	MaxRawHighlights = 1.0

	// RawDevelopSourceSensor indicates the image was developed from 16-bit
	// linear sensor data via dcraw_emu or dcraw.
	RawDevelopSourceSensor = "sensor"
	// RawDevelopSourcePreview indicates the image fell back to the RAW's
	// embedded preview because no external RAW sensor decoder was available or
	// the namespace had no host path.
	RawDevelopSourcePreview = "preview"

	rawDevelopPreviewTimeout = 30 * time.Second
	rawDevelopExportTimeout  = 60 * time.Second
	rawPreviewJPEGQuality    = 85
	rawExportJPEGQuality     = 92
	rawHighlightKnee         = 0.35
	rawHighlightStrength     = 1.2
	rawHighlightClipAnchor   = 0.95
)

var (
	// ErrNotRawPhoto is returned when RAW development is requested for a file
	// that does not have a camera RAW extension.
	ErrNotRawPhoto error = serverutil.NewHttpError(http.StatusUnprocessableEntity, "photo is not a camera RAW file")
	// ErrInvalidRawDevelop is returned for malformed or out-of-range RAW
	// development settings.
	ErrInvalidRawDevelop error = serverutil.NewHttpError(http.StatusBadRequest, "invalid RAW development settings")
)

// rawDevelopSem serializes heavy RAW sensor development to one operation at a
// time on top of iosemutil.Raw, matching heicDecodeSem and jxlDecodeSem so low-
// memory ARM appliances never overlap two large demosaics (#4208).
var rawDevelopSem = make(chan struct{}, 1)

// validRawWhiteBalance lists the accepted WhiteBalance values.
var validRawWhiteBalance = map[string]struct{}{
	"":            {},
	"as_shot":     {},
	"auto":        {},
	"daylight":    {},
	"cloudy":      {},
	"shade":       {},
	"tungsten":    {},
	"fluorescent": {},
	"flash":       {},
}

// RawDevelopRecipe holds the non-destructive development instructions for a
// camera RAW photo (#4208). The original RAW file is never modified; the
// recipe lives beside it in .quark-originals/<name>.json.
type RawDevelopRecipe struct {
	// Exposure adjusts brightness in EV stops, from -2 to +2 (0 unchanged).
	Exposure float64 `json:"exposure,omitempty"`
	// Warmth shifts white balance from cool (-1) to warm (+1) (0 as-shot).
	Warmth float64 `json:"warmth,omitempty"`
	// Tint shifts white balance from green (-1) to magenta (+1) (0 as-shot).
	Tint float64 `json:"tint,omitempty"`
	// Highlights recovers detail in bright areas, from 0 to 1.
	Highlights float64 `json:"highlights,omitempty"`
	// WhiteBalance selects a camera white balance preset: "" / "as_shot",
	// "auto", "daylight", "cloudy", "shade", "tungsten", "fluorescent", or "flash".
	WhiteBalance string `json:"whiteBalance,omitempty"`
}

// Normalized returns r with canonical WhiteBalance ("as_shot" normalized to "").
func (r RawDevelopRecipe) Normalized() RawDevelopRecipe {
	if r.WhiteBalance == "as_shot" {
		r.WhiteBalance = ""
	}
	return r
}

// IsIdentity reports whether r changes nothing from the camera's as-shot look.
func (r RawDevelopRecipe) IsIdentity() bool {
	n := r.Normalized()
	return n.Exposure == 0 && n.Warmth == 0 && n.Tint == 0 && n.Highlights == 0 && n.WhiteBalance == ""
}

// Version returns a short deterministic digest of r for thumbnail cache keys
// and versioned URLs, or "" when r is the identity recipe or invalid.
func (r RawDevelopRecipe) Version() string {
	n := r.Normalized()
	if n.Validate() != nil || n.IsIdentity() {
		return ""
	}
	body, err := json.Marshal(n)
	if err != nil {
		return ""
	}
	sum := sha256.Sum256(body)
	return hex.EncodeToString(sum[:4])
}

// Validate checks that every field of r is finite and within its documented range.
func (r RawDevelopRecipe) Validate() error {
	for _, field := range []struct {
		name     string
		val      float64
		min, max float64
	}{
		{"exposure", r.Exposure, MinRawExposure, MaxRawExposure},
		{"warmth", r.Warmth, MinRawWarmth, MaxRawWarmth},
		{"tint", r.Tint, MinRawTint, MaxRawTint},
		{"highlights", r.Highlights, MinRawHighlights, MaxRawHighlights},
	} {
		if math.IsNaN(field.val) || math.IsInf(field.val, 0) || field.val < field.min || field.val > field.max {
			return fmt.Errorf("%w: %s must be from %g to %g", ErrInvalidRawDevelop, field.name, field.min, field.max)
		}
	}
	if _, ok := validRawWhiteBalance[r.WhiteBalance]; !ok {
		return fmt.Errorf("%w: unknown whiteBalance %q", ErrInvalidRawDevelop, r.WhiteBalance)
	}
	return nil
}

// RawDevelopMathParams are the precomputed linear-light multipliers derived
// from a RawDevelopRecipe for fast per-pixel evaluation.
type RawDevelopMathParams struct {
	ExposureGain float64
	RGain        float64
	GGain        float64
	BGain        float64
	Highlights   float64
}

// presetWhiteBalanceShift returns the relative (warmth, tint) shift for a named
// white balance preset.
func presetWhiteBalanceShift(preset string) (warmth, tint float64) {
	switch preset {
	case "cloudy":
		return 0.18, 0.02
	case "shade":
		return 0.32, 0.04
	case "tungsten":
		return -0.42, -0.04
	case "fluorescent":
		return -0.18, 0.16
	case "flash":
		return 0.08, 0.01
	default:
		return 0, 0
	}
}

// RawRecipeMultipliers returns luminance-normalized linear RGB multipliers for
// recipe's white balance preset, warmth, and tint. Pure function.
func RawRecipeMultipliers(recipe RawDevelopRecipe) (rGain, gGain, bGain float64) {
	pw, pt := presetWhiteBalanceShift(recipe.WhiteBalance)
	w := clampFloat(pw+recipe.Warmth, -1.5, 1.5)
	t := clampFloat(pt+recipe.Tint, -1.5, 1.5)

	r := math.Pow(2.0, 0.45*w+0.15*t)
	g := math.Pow(2.0, -0.20*t)
	b := math.Pow(2.0, -0.45*w+0.15*t)
	luma := 0.2126*r + 0.7152*g + 0.0722*b
	if luma <= 0 {
		return 1, 1, 1
	}
	return r / luma, g / luma, b / luma
}

// PrepareRawDevelopMath precomputes linear-light development parameters for recipe.
func PrepareRawDevelopMath(recipe RawDevelopRecipe) RawDevelopMathParams {
	rGain, gGain, bGain := RawRecipeMultipliers(recipe)
	return RawDevelopMathParams{
		ExposureGain: math.Pow(2.0, recipe.Exposure),
		RGain:        rGain,
		GGain:        gGain,
		BGain:        bGain,
		Highlights:   clampFloat(recipe.Highlights, 0, 1),
	}
}

// ApplyRawDevelopPixel develops one linear-light RGB pixel (r, g, b >= 0,
// nominal white at 1.0, unclipped sensor headroom allowed above 1.0) into an
// 8-bit sRGB pixel. Pure function.
func ApplyRawDevelopPixel(r, g, b float64, p RawDevelopMathParams) (uint8, uint8, uint8) {
	if r < 0 {
		r = 0
	}
	if g < 0 {
		g = 0
	}
	if b < 0 {
		b = 0
	}

	// 1. White balance multipliers in linear light.
	r *= p.RGain
	g *= p.GGain
	b *= p.BGain

	// 2. Exposure in EV stops.
	r *= p.ExposureGain
	g *= p.ExposureGain
	b *= p.ExposureGain

	// 3. Highlight reconstruction and smooth shoulder roll-off.
	if p.Highlights > 0 {
		r, g, b = recoverLinearHighlights(r, g, b, p.Highlights)
	}

	// 4. Clamp to displayable sRGB linear gamut and apply IEC 61966-2-1 gamma.
	return linearToSRGBUint8(r), linearToSRGBUint8(g), linearToSRGBUint8(b)
}

// recoverLinearHighlights performs classic unclipped-channel highlight
// reconstruction (preventing magenta/pink color casts when one channel clips
// before the others) followed by a C1-continuous Reinhard highlight shoulder
// above rawHighlightKnee that pulls bright sensor headroom back into [0, 1].
func recoverLinearHighlights(r, g, b, strength float64) (float64, float64, float64) {
	maxC := max(r, max(g, b))
	minC := min(r, min(g, b))

	// Classic partial-clip desaturation: if at least one channel is past the
	// clip anchor while another is still unclipped, smoothly blend toward
	// luminance-preserving highlight neutrality proportional to strength.
	if maxC > rawHighlightClipAnchor && minC < rawHighlightClipAnchor {
		luma := 0.2126*r + 0.7152*g + 0.0722*b
		over := clampFloat((maxC-rawHighlightClipAnchor)/0.55, 0, 1)
		blend := strength * over * 0.75
		r = r + blend*(luma-r)
		g = g + blend*(luma-g)
		b = b + blend*(luma-b)
	}

	// Smooth linear highlight shoulder compression above rawHighlightKnee.
	luma := 0.2126*r + 0.7152*g + 0.0722*b
	if luma > rawHighlightKnee {
		span := 1.0 - rawHighlightKnee
		t := (luma - rawHighlightKnee) / span
		tComp := t / (1.0 + rawHighlightStrength*t)
		newLuma := rawHighlightKnee + span*((1.0-strength)*t+strength*tComp)
		scale := newLuma / luma
		r *= scale
		g *= scale
		b *= scale
	}

	return r, g, b
}

// LinearToSRGB encodes linear light [0, 1] using the IEC 61966-2-1 sRGB
// transfer function.
func LinearToSRGB(v float64) float64 {
	if v <= 0 {
		return 0
	}
	if v >= 1 {
		return 1
	}
	if v <= 0.0031308 {
		return 12.92 * v
	}
	return 1.055*math.Pow(v, 1.0/2.4) - 0.055
}

func linearToSRGBUint8(v float64) uint8 {
	s := LinearToSRGB(v)
	return uint8(math.Round(s * 255.0))
}

// srgbToLinearTable maps 8-bit sRGB channel values to linear light [0, 1].
var srgbToLinearTable = func() [256]float64 {
	var lut [256]float64
	for i := range 256 {
		s := float64(i) / 255.0
		if s <= 0.04045 {
			lut[i] = s / 12.92
		} else {
			lut[i] = math.Pow((s+0.055)/1.055, 2.4)
		}
	}
	return lut
}()

// SRGBToLinear converts an 8-bit sRGB channel value to linear light [0, 1].
func SRGBToLinear(u uint8) float64 {
	return srgbToLinearTable[u]
}

// RawDevelopStats accumulates single-pass linear pixel statistics for
// deterministic Auto RAW development.
type RawDevelopStats struct {
	PixelCount   int64
	LogLumaSum   float64
	LumaHist     [256]int64
	MidtoneCount int64
	MidtoneRSum  float64
	MidtoneGSum  float64
	MidtoneBSum  float64
	BrightCount  int64
}

// Add incorporates one linear RGB pixel into the running statistics.
func (s *RawDevelopStats) Add(r, g, b float64) {
	if r < 0 {
		r = 0
	}
	if g < 0 {
		g = 0
	}
	if b < 0 {
		b = 0
	}
	luma := 0.2126*r + 0.7152*g + 0.0722*b
	s.PixelCount++
	s.LogLumaSum += math.Log(max(luma, 1e-4))
	bin := int(math.Round(LinearToSRGB(luma) * 255.0))
	if bin < 0 {
		bin = 0
	} else if bin > 255 {
		bin = 255
	}
	s.LumaHist[bin]++

	maxC := max(r, max(g, b))
	if maxC > 0.85 {
		s.BrightCount++
	}
	if luma >= 0.05 && luma <= 0.70 && maxC < 0.92 {
		s.MidtoneCount++
		s.MidtoneRSum += r
		s.MidtoneGSum += g
		s.MidtoneBSum += b
	}
}

// ComputeAutoRawRecipe deterministically derives Brightness (Exposure),
// Warmth, and Bring back bright areas (Highlights) from stats. Pure function.
func ComputeAutoRawRecipe(stats RawDevelopStats) RawDevelopRecipe {
	if stats.PixelCount == 0 {
		return RawDevelopRecipe{}
	}

	// 1. Exposure: move geometric-mean luminance gently toward 0.18 mid-gray,
	// holding back positive push when upper highlights are already bright.
	geoMean := math.Exp(stats.LogLumaSum / float64(stats.PixelCount))
	rawEV := math.Log2(0.18/max(geoMean, 1e-4)) * 0.75
	p98 := histPercentile(stats.LumaHist, stats.PixelCount, 0.98)
	if rawEV > 0 && p98 > 0.88 {
		headroom := clampFloat((0.98-p98)/0.10, 0, 1)
		rawEV *= headroom
	}
	exposure := clampFloat(rawEV, -1.5, 1.5)
	if math.Abs(exposure) < 0.08 {
		exposure = 0
	}
	exposure = roundStep(exposure, 0.05)

	// 2. Warmth: damped gray-world red/blue balance over non-clipped midtones.
	warmth := 0.0
	if stats.MidtoneCount > 0 && stats.MidtoneRSum > 1e-6 && stats.MidtoneBSum > 1e-6 {
		rbRatio := stats.MidtoneRSum / stats.MidtoneBSum
		// Because warmth scales R/B by 2^(0.90*w), -log2(rb)/0.90 neutralizes
		// the cast; 50% damping preserves intentional warm/cool lighting.
		w := (-math.Log2(rbRatio) / 0.90) * 0.50
		warmth = clampFloat(w, -0.6, 0.6)
		if math.Abs(warmth) < 0.05 {
			warmth = 0
		}
		warmth = roundStep(warmth, 0.05)
	}

	// 3. Highlight recovery: engage when bright/clipped pixels are present or
	// when exposure was lifted on an image with bright regions.
	brightFrac := float64(stats.BrightCount) / float64(stats.PixelCount)
	highlights := 0.0
	if brightFrac > 0.02 {
		highlights = clampFloat((brightFrac-0.02)*3.5, 0, 0.85)
	} else if exposure > 0.25 && p98 > 0.78 {
		highlights = clampFloat((p98-0.78)*2.0, 0, 0.50)
	}
	if highlights < 0.05 {
		highlights = 0
	}
	highlights = roundStep(highlights, 0.05)

	return RawDevelopRecipe{
		Exposure:   exposure,
		Warmth:     warmth,
		Highlights: highlights,
	}
}

func histPercentile(hist [256]int64, total int64, p float64) float64 {
	target := int64(math.Ceil(float64(total) * p))
	var seen int64
	for i, c := range hist {
		seen += c
		if seen >= target {
			return float64(i) / 255.0
		}
	}
	return 1.0
}

func roundStep(v, step float64) float64 {
	r := math.Round(v/step) * step
	if r == 0 {
		return 0
	}
	return r
}

func clampFloat(v, lo, hi float64) float64 {
	if v < lo {
		return lo
	}
	if v > hi {
		return hi
	}
	return v
}

// acquireRawDevelopSlot ensures at most one heavy RAW sensor decode runs at a
// time across the server, honoring context cancellation.
func acquireRawDevelopSlot(ctx context.Context) (func(), error) {
	select {
	case rawDevelopSem <- struct{}{}:
		return func() { <-rawDevelopSem }, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

// ppmStream reads a binary P6 PPM (8-bit or 16-bit big-endian RGB) row by row
// from r without buffering the full image.
type ppmStream struct {
	r      *bufio.Reader
	width  int
	height int
	maxVal int
	rawRow []byte
}

func newPPMStream(r io.Reader) (*ppmStream, error) {
	br := bufio.NewReaderSize(r, 64*1024)
	magic, err := readPPMToken(br)
	if err != nil {
		return nil, fmt.Errorf("read PPM magic: %w", err)
	}
	if magic != "P6" {
		return nil, fmt.Errorf("unsupported PPM format %q (want P6)", magic)
	}
	wTok, err := readPPMToken(br)
	if err != nil {
		return nil, fmt.Errorf("read PPM width: %w", err)
	}
	hTok, err := readPPMToken(br)
	if err != nil {
		return nil, fmt.Errorf("read PPM height: %w", err)
	}
	mTok, err := readPPMToken(br)
	if err != nil {
		return nil, fmt.Errorf("read PPM maxval: %w", err)
	}
	w, err := strconv.Atoi(wTok)
	if err != nil || w <= 0 {
		return nil, fmt.Errorf("invalid PPM width %q", wTok)
	}
	h, err := strconv.Atoi(hTok)
	if err != nil || h <= 0 {
		return nil, fmt.Errorf("invalid PPM height %q", hTok)
	}
	maxVal, err := strconv.Atoi(mTok)
	if err != nil || maxVal <= 0 || maxVal > 65535 {
		return nil, fmt.Errorf("invalid PPM maxval %q", mTok)
	}

	// Enforce the shared pixel and byte decode budgets BEFORE allocating any
	// scanline or output buffer (#2762, #4208).
	pixels := int64(w) * int64(h)
	if pixels > MaxDecodePixels {
		return nil, fmt.Errorf("%w: %d × %d RAW is over %d pixels", ErrImageTooLarge, w, h, MaxDecodePixels)
	}
	if pixels*4 > MaxDecodeBytes {
		return nil, fmt.Errorf("%w: %d × %d RAW exceeds %d decode bytes", ErrImageTooLarge, w, h, MaxDecodeBytes)
	}

	bytesPerSample := 1
	if maxVal > 255 {
		bytesPerSample = 2
	}
	return &ppmStream{
		r:      br,
		width:  w,
		height: h,
		maxVal: maxVal,
		rawRow: make([]byte, w*3*bytesPerSample),
	}, nil
}

// readPPMToken reads the next whitespace-delimited PPM header token, skipping
// '#' comments and consuming the single trailing whitespace byte after maxval.
func readPPMToken(br *bufio.Reader) (string, error) {
	var b strings.Builder
	for {
		ch, err := br.ReadByte()
		if err != nil {
			return "", err
		}
		if ch == '#' {
			for {
				c, err := br.ReadByte()
				if err != nil {
					return "", err
				}
				if c == '\n' {
					break
				}
			}
			continue
		}
		if isPPMSpace(ch) {
			if b.Len() > 0 {
				return b.String(), nil
			}
			continue
		}
		b.WriteByte(ch)
		if b.Len() > 32 {
			return "", errors.New("PPM header token too long")
		}
	}
}

func isPPMSpace(ch byte) bool {
	return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n'
}

// ReadLinearRow reads one scanline into dst (length >= width*3) as linear
// RGB triples normalized to [0, 1].
func (p *ppmStream) ReadLinearRow(dst []float64) error {
	if _, err := io.ReadFull(p.r, p.rawRow); err != nil {
		return err
	}
	inv := 1.0 / float64(p.maxVal)
	if p.maxVal > 255 {
		for i := range p.width * 3 {
			dst[i] = float64(binary.BigEndian.Uint16(p.rawRow[i*2:])) * inv
		}
	} else {
		for i := range p.width * 3 {
			dst[i] = float64(p.rawRow[i]) * inv
		}
	}
	return nil
}

// RawDevelopDecoderName returns the active RAW sensor decoder name
// ("dcraw_emu" or "dcraw"), or "preview" when none is installed on PATH.
func RawDevelopDecoderName() string {
	if name, _, ok := FindRawSensorDecoder(); ok {
		return name
	}
	return RawDevelopSourcePreview
}

// DevelopRawPreviewParams asks for a developed JPEG preview of a RAW photo.
type DevelopRawPreviewParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	RelPath string
	Recipe  RawDevelopRecipe
	MaxSide int
	Dest    io.Writer
}

// DevelopRawPreviewResult describes a rendered RAW preview.
type DevelopRawPreviewResult struct {
	Width  int
	Height int
	Source string
}

// DevelopRawImageParams asks for an upright developed image of a RAW photo.
type DevelopRawImageParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	RelPath string
	Recipe  RawDevelopRecipe
	// MaxSide caps the long side in pixels. Zero renders at full resolution.
	MaxSide int
}

// DevelopRawImageResult holds an upright developed RAW image and its source.
type DevelopRawImageResult struct {
	Image  *image.RGBA
	Width  int
	Height int
	Source string
}

// DevelopRawImage renders an upright RGBA image of a camera RAW photo with
// recipe applied, bounded to MaxSide on its long side (or full size when
// MaxSide <= 0).
func DevelopRawImage(params DevelopRawImageParams) (DevelopRawImageResult, error) {
	if !IsRawFile(params.RelPath) {
		return DevelopRawImageResult{}, ErrNotRawPhoto
	}
	if err := params.Recipe.Validate(); err != nil {
		return DevelopRawImageResult{}, err
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	if err := statEditPhoto(ctx, params.FS, params.RelPath); err != nil {
		return DevelopRawImageResult{}, err
	}

	release, err := acquireRawDevelopSlot(ctx)
	if err != nil {
		return DevelopRawImageResult{}, err
	}
	defer release()

	mathParams := PrepareRawDevelopMath(params.Recipe)
	if hostPath, pathErr := HostPath(ctx, params.FS, params.RelPath); pathErr == nil {
		if _, _, ok := FindRawSensorDecoder(); ok {
			res, sensorErr := developImageFromSensor(ctx, hostPath, params.Recipe, mathParams, params.MaxSide)
			if sensorErr == nil {
				return res, nil
			}
			if errors.Is(sensorErr, ErrImageTooLarge) || ctx.Err() != nil {
				return DevelopRawImageResult{}, sensorErr
			}
			slog.Warn("photos: RAW sensor develop failed, falling back to embedded preview", "path", params.RelPath, "err", sensorErr)
		}
	}

	return developImageFromEmbedded(ctx, params.FS, params.RelPath, mathParams, params.MaxSide)
}

// DevelopRawPreview renders a bounded-size JPEG preview of a camera RAW photo
// with recipe applied. When dcraw_emu or dcraw is installed and FS implements
// vfs.HostPather, it streams half-size 16-bit linear sensor data directly into
// a bounded preview accumulator; otherwise it falls back to the embedded
// preview decoded in pure Go.
func DevelopRawPreview(params DevelopRawPreviewParams) (DevelopRawPreviewResult, error) {
	res, err := DevelopRawImage(DevelopRawImageParams{
		Ctx:     params.Ctx,
		FS:      params.FS,
		RelPath: params.RelPath,
		Recipe:  params.Recipe,
		MaxSide: previewSide(params.MaxSide),
	})
	if err != nil {
		return DevelopRawPreviewResult{}, err
	}
	if err := jpeg.Encode(params.Dest, res.Image, &jpeg.Options{Quality: rawPreviewJPEGQuality}); err != nil {
		return DevelopRawPreviewResult{}, err
	}
	return DevelopRawPreviewResult{Width: res.Width, Height: res.Height, Source: res.Source}, nil
}

func developImageFromSensor(
	ctx context.Context,
	hostPath string,
	recipe RawDevelopRecipe,
	mathParams RawDevelopMathParams,
	side int,
) (DevelopRawImageResult, error) {
	timeout := rawDevelopExportTimeout
	halfSize := false
	if side > 0 && side <= MaxPreviewSide {
		timeout = rawDevelopPreviewTimeout
		halfSize = true
	}
	runCtx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()

	proc, err := startRawSensorDecode(runCtx, hostPath, rawSensorDecodeOptions{
		HalfSize:          halfSize,
		AutoWB:            recipe.WhiteBalance == "auto",
		RebuildHighlights: recipe.Highlights > 0,
	})
	if err != nil {
		return DevelopRawImageResult{}, err
	}

	ppm, err := newPPMStream(proc.Stdout())
	if err != nil {
		proc.Abort()
		return DevelopRawImageResult{}, err
	}

	pw, ph := scaledBounds(ppm.width, ppm.height, side)
	// Accumulate linear RGB directly into the bounded grid (pw × ph)
	// while streaming one source scanline at a time.
	accum := make([]float64, pw*ph*3)
	counts := make([]int, pw*ph)
	row := make([]float64, ppm.width*3)

	for sy := range ppm.height {
		if err := runCtx.Err(); err != nil {
			proc.Abort()
			return DevelopRawImageResult{}, err
		}
		if err := ppm.ReadLinearRow(row); err != nil {
			proc.Abort()
			return DevelopRawImageResult{}, fmt.Errorf("read RAW sensor row %d: %w", sy, err)
		}
		dy := sy * ph / ppm.height
		rowBase := dy * pw
		for sx := range ppm.width {
			dx := sx * pw / ppm.width
			idx := rowBase + dx
			off := idx * 3
			src := sx * 3
			accum[off] += row[src]
			accum[off+1] += row[src+1]
			accum[off+2] += row[src+2]
			counts[idx]++
		}
	}
	if err := proc.Wait(); err != nil {
		return DevelopRawImageResult{}, err
	}

	out := image.NewRGBA(image.Rect(0, 0, pw, ph))
	for y := range ph {
		for x := range pw {
			idx := y*pw + x
			n := float64(max(counts[idx], 1))
			off := idx * 3
			r, g, b := ApplyRawDevelopPixel(accum[off]/n, accum[off+1]/n, accum[off+2]/n, mathParams)
			out.SetRGBA(x, y, color.RGBA{R: r, G: g, B: b, A: 255})
		}
	}
	return DevelopRawImageResult{Image: out, Width: pw, Height: ph, Source: RawDevelopSourceSensor}, nil
}

func developImageFromEmbedded(
	ctx context.Context,
	fsys vfs.VFS,
	relPath string,
	mathParams RawDevelopMathParams,
	side int,
) (DevelopRawImageResult, error) {
	decoded, err := DecodeRaw(DecodeRawParams{Ctx: ctx, FS: fsys, RelPath: relPath})
	if err != nil {
		return DevelopRawImageResult{}, err
	}
	img := decoded.Upright()
	bounds := img.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	pw, ph := scaledBounds(w, h, side)
	fetch := fetcher(img)

	out := image.NewRGBA(image.Rect(0, 0, pw, ph))
	for y := range ph {
		y0 := y * h / ph
		y1 := max((y+1)*h/ph, y0+1)
		for x := range pw {
			x0 := x * w / pw
			x1 := max((x+1)*w/pw, x0+1)
			var lr, lg, lb float64
			var n float64
			for sy := y0; sy < y1; sy++ {
				for sx := x0; sx < x1; sx++ {
					c := fetch(sx, sy)
					lr += SRGBToLinear(c.R)
					lg += SRGBToLinear(c.G)
					lb += SRGBToLinear(c.B)
					n++
				}
			}
			r, g, b := ApplyRawDevelopPixel(lr/n, lg/n, lb/n, mathParams)
			out.SetRGBA(x, y, color.RGBA{R: r, G: g, B: b, A: 255})
		}
	}
	return DevelopRawImageResult{Image: out, Width: pw, Height: ph, Source: RawDevelopSourcePreview}, nil
}

// AutoRawDevelopParams asks for automatic RAW development settings.
type AutoRawDevelopParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	RelPath string
}

// AutoRawDevelopResult holds the computed recipe and which source was analyzed.
type AutoRawDevelopResult struct {
	Recipe RawDevelopRecipe
	Source string
}

// AutoRawDevelop streams half-size sensor data (or the embedded preview
// fallback) through RawDevelopStats with O(width) memory and computes a
// deterministic starting recipe.
func AutoRawDevelop(params AutoRawDevelopParams) (AutoRawDevelopResult, error) {
	if !IsRawFile(params.RelPath) {
		return AutoRawDevelopResult{}, ErrNotRawPhoto
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	if err := statEditPhoto(ctx, params.FS, params.RelPath); err != nil {
		return AutoRawDevelopResult{}, err
	}

	release, err := acquireRawDevelopSlot(ctx)
	if err != nil {
		return AutoRawDevelopResult{}, err
	}
	defer release()

	if hostPath, pathErr := HostPath(ctx, params.FS, params.RelPath); pathErr == nil {
		if _, _, ok := FindRawSensorDecoder(); ok {
			res, sensorErr := autoFromSensor(ctx, hostPath)
			if sensorErr == nil {
				return res, nil
			}
			if errors.Is(sensorErr, ErrImageTooLarge) || ctx.Err() != nil {
				return AutoRawDevelopResult{}, sensorErr
			}
			slog.Warn("photos: RAW sensor auto analysis failed, falling back to embedded preview", "path", params.RelPath, "err", sensorErr)
		}
	}

	decoded, err := DecodeRaw(DecodeRawParams{Ctx: ctx, FS: params.FS, RelPath: params.RelPath})
	if err != nil {
		return AutoRawDevelopResult{}, err
	}
	img := decoded.Upright()
	bounds := img.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	fetch := fetcher(img)
	var stats RawDevelopStats
	for y := range h {
		for x := range w {
			c := fetch(x, y)
			stats.Add(SRGBToLinear(c.R), SRGBToLinear(c.G), SRGBToLinear(c.B))
		}
	}
	return AutoRawDevelopResult{
		Recipe: ComputeAutoRawRecipe(stats),
		Source: RawDevelopSourcePreview,
	}, nil
}

func autoFromSensor(ctx context.Context, hostPath string) (AutoRawDevelopResult, error) {
	runCtx, cancel := context.WithTimeout(ctx, rawDevelopPreviewTimeout)
	defer cancel()

	proc, err := startRawSensorDecode(runCtx, hostPath, rawSensorDecodeOptions{
		HalfSize: true,
	})
	if err != nil {
		return AutoRawDevelopResult{}, err
	}
	ppm, err := newPPMStream(proc.Stdout())
	if err != nil {
		proc.Abort()
		return AutoRawDevelopResult{}, err
	}

	var stats RawDevelopStats
	row := make([]float64, ppm.width*3)
	for sy := range ppm.height {
		if err := runCtx.Err(); err != nil {
			proc.Abort()
			return AutoRawDevelopResult{}, err
		}
		if err := ppm.ReadLinearRow(row); err != nil {
			proc.Abort()
			return AutoRawDevelopResult{}, fmt.Errorf("read RAW sensor row %d: %w", sy, err)
		}
		for sx := range ppm.width {
			off := sx * 3
			stats.Add(row[off], row[off+1], row[off+2])
		}
	}
	if err := proc.Wait(); err != nil {
		return AutoRawDevelopResult{}, err
	}
	return AutoRawDevelopResult{
		Recipe: ComputeAutoRawRecipe(stats),
		Source: RawDevelopSourceSensor,
	}, nil
}

// DevelopRawExportParams renders a full-size JPEG copy from a camera RAW file.
type DevelopRawExportParams struct {
	Ctx     context.Context
	FS      vfs.VFS
	Bus     *eventbus.Bus
	Serial  string
	Store   *EditStore
	RelPath string
	DestDir string
	Recipe  RawDevelopRecipe
}

// DevelopRawExportResult names the saved JPEG copy and how it was developed.
type DevelopRawExportResult struct {
	Path   string
	Source string
}

// StreamDevelopedRawJPEGParams streams a full-size developed JPEG of a RAW photo.
type StreamDevelopedRawJPEGParams struct {
	Ctx        context.Context
	FS         vfs.VFS
	RelPath    string
	Recipe     RawDevelopRecipe
	Quality    int
	Metadata   MetadataPolicy
	SourceExif []byte
	Dest       io.Writer
}

// StreamDevelopedRawJPEGResult reports the dimensions and source of a streamed RAW JPEG.
type StreamDevelopedRawJPEGResult struct {
	Width  int
	Height int
	Source string
}

// StreamDevelopedRawJPEG develops a full-size JPEG from sensor data (or the
// embedded preview fallback) directly onto Dest in 16-row bands, keeping peak
// heap bounded to one MCU band. Failures before the first byte reaches Dest
// wrap ErrRenderNotStarted.
func StreamDevelopedRawJPEG(params StreamDevelopedRawJPEGParams) (StreamDevelopedRawJPEGResult, error) {
	if !IsRawFile(params.RelPath) {
		return StreamDevelopedRawJPEGResult{}, errors.Join(ErrRenderNotStarted, ErrNotRawPhoto)
	}
	if err := params.Recipe.Validate(); err != nil {
		return StreamDevelopedRawJPEGResult{}, errors.Join(ErrRenderNotStarted, err)
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	if err := statEditPhoto(ctx, params.FS, params.RelPath); err != nil {
		return StreamDevelopedRawJPEGResult{}, errors.Join(ErrRenderNotStarted, err)
	}

	release, err := acquireRawDevelopSlot(ctx)
	if err != nil {
		return StreamDevelopedRawJPEGResult{}, errors.Join(ErrRenderNotStarted, err)
	}
	defer release()

	quality := params.Quality
	if quality <= 0 {
		quality = rawExportJPEGQuality
	}
	quality = min(max(quality, 1), 100)
	mathParams := PrepareRawDevelopMath(params.Recipe)

	if hostPath, pathErr := HostPath(ctx, params.FS, params.RelPath); pathErr == nil {
		if _, _, ok := FindRawSensorDecoder(); ok {
			res, sensorErr := streamDevelopedFromSensor(ctx, params, hostPath, mathParams, quality)
			if sensorErr == nil {
				return res, nil
			}
			// Only fall back to the embedded preview when nothing was written yet.
			if !errors.Is(sensorErr, ErrRenderNotStarted) || errors.Is(sensorErr, ErrImageTooLarge) || ctx.Err() != nil {
				return StreamDevelopedRawJPEGResult{}, sensorErr
			}
			slog.Warn("photos: RAW sensor stream failed, falling back to embedded preview", "path", params.RelPath, "err", sensorErr)
		}
	}

	return streamDevelopedFromEmbedded(ctx, params, mathParams, quality)
}

// DevelopRawExport streams a full-size developed JPEG from sensor data (or the
// embedded preview fallback) into EditStore.SaveCopy. The original RAW file is
// never modified, and peak Go heap stays bounded to one 16-row JPEG MCU band.
func DevelopRawExport(params DevelopRawExportParams) (DevelopRawExportResult, error) {
	if !IsRawFile(params.RelPath) {
		return DevelopRawExportResult{}, ErrNotRawPhoto
	}
	if err := params.Recipe.Validate(); err != nil {
		return DevelopRawExportResult{}, err
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	if err := statEditPhoto(ctx, params.FS, params.RelPath); err != nil {
		return DevelopRawExportResult{}, err
	}

	pr, pw := io.Pipe()
	type streamRes struct {
		res StreamDevelopedRawJPEGResult
		err error
	}
	ch := make(chan streamRes, 1)
	go func() {
		res, err := StreamDevelopedRawJPEG(StreamDevelopedRawJPEGParams{
			Ctx:     ctx,
			FS:      params.FS,
			RelPath: params.RelPath,
			Recipe:  params.Recipe,
			Quality: rawExportJPEGQuality,
			Dest:    pw,
		})
		_ = pw.CloseWithError(err)
		ch <- streamRes{res: res, err: err}
	}()

	saved, saveErr := params.Store.SaveCopy(SaveCopyParams{
		Ctx:     ctx,
		FS:      params.FS,
		Bus:     params.Bus,
		Serial:  params.Serial,
		Path:    params.RelPath,
		DestDir: params.DestDir,
		Content: pr,
	})
	_ = pr.Close()
	sr := <-ch
	if saveErr != nil {
		if sr.err != nil {
			return DevelopRawExportResult{}, sr.err
		}
		return DevelopRawExportResult{}, saveErr
	}
	if sr.err != nil {
		return DevelopRawExportResult{}, sr.err
	}
	return DevelopRawExportResult{Path: saved.Path, Source: sr.res.Source}, nil
}

// streamingPPMImage implements image.Image over a streaming ppmStream in
// 16-row bands (matching jpeg.Encode's MCU traversal) so full-size RAW export
// never holds the full decoded image in memory.
type streamingPPMImage struct {
	ctx      context.Context
	ppm      *ppmStream
	params   RawDevelopMathParams
	bounds   image.Rectangle
	band     *image.RGBA
	rowBuf   []float64
	bandRows int
	nextRow  int
	err      error
}

func newStreamingPPMImage(ctx context.Context, ppm *ppmStream, params RawDevelopMathParams) *streamingPPMImage {
	bandRows := min(jpegBlockRows, ppm.height)
	return &streamingPPMImage{
		ctx:      ctx,
		ppm:      ppm,
		params:   params,
		bounds:   image.Rect(0, 0, ppm.width, ppm.height),
		band:     image.NewRGBA(image.Rectangle{}),
		rowBuf:   make([]float64, ppm.width*3),
		bandRows: bandRows,
	}
}

func (s *streamingPPMImage) ColorModel() color.Model { return color.RGBAModel }
func (s *streamingPPMImage) Bounds() image.Rectangle { return s.bounds }

func (s *streamingPPMImage) At(x, y int) color.Color {
	if s.err != nil {
		return color.RGBA{A: 255}
	}
	if y < s.band.Rect.Min.Y || y >= s.band.Rect.Max.Y {
		s.loadBand(y)
	}
	if s.err != nil || !image.Pt(x, y).In(s.band.Rect) {
		return color.RGBA{A: 255}
	}
	return s.band.RGBAAt(x, y)
}

func (s *streamingPPMImage) loadBand(targetY int) {
	if targetY < s.nextRow {
		s.err = fmt.Errorf("non-sequential RAW scanline access at row %d (already at %d)", targetY, s.nextRow)
		return
	}
	y0 := s.nextRow
	y1 := min(y0+s.bandRows, s.ppm.height)
	for targetY >= y1 {
		// Advance any skipped rows sequentially if encoder jumps ahead.
		for range y1 - y0 {
			if err := s.ppm.ReadLinearRow(s.rowBuf); err != nil {
				s.err = err
				return
			}
			s.nextRow++
		}
		y0 = s.nextRow
		y1 = min(y0+s.bandRows, s.ppm.height)
	}
	h := y1 - y0
	if cap(s.band.Pix) < 4*s.ppm.width*s.bandRows {
		s.band = image.NewRGBA(image.Rect(0, y0, s.ppm.width, y1))
	} else {
		s.band.Rect = image.Rect(0, y0, s.ppm.width, y1)
		s.band.Stride = 4 * s.ppm.width
		s.band.Pix = s.band.Pix[:4*s.ppm.width*h]
	}
	for y := y0; y < y1; y++ {
		if s.ctx != nil && s.ctx.Err() != nil {
			s.err = s.ctx.Err()
			return
		}
		if err := s.ppm.ReadLinearRow(s.rowBuf); err != nil {
			s.err = err
			return
		}
		s.nextRow++
		for x := range s.ppm.width {
			off := x * 3
			r, g, b := ApplyRawDevelopPixel(s.rowBuf[off], s.rowBuf[off+1], s.rowBuf[off+2], s.params)
			s.band.SetRGBA(x, y, color.RGBA{R: r, G: g, B: b, A: 255})
		}
	}
}

func rawJPEGWriter(dest io.Writer, sourceExif []byte, policy MetadataPolicy, width, height int) io.Writer {
	if len(sourceExif) == 0 || !policy.Valid() {
		return dest
	}
	exif, err := RewriteExif(RewriteExifParams{
		Exif: sourceExif, Policy: policy, Width: width, Height: height,
	})
	if err != nil || len(exif) == 0 {
		return dest
	}
	return &insertWriter{w: dest, after: 2, insert: jpegApp1(exif)}
}

func streamDevelopedFromSensor(
	ctx context.Context,
	params StreamDevelopedRawJPEGParams,
	hostPath string,
	mathParams RawDevelopMathParams,
	quality int,
) (StreamDevelopedRawJPEGResult, error) {
	runCtx, cancel := context.WithTimeout(ctx, rawDevelopExportTimeout)
	defer cancel()

	proc, err := startRawSensorDecode(runCtx, hostPath, rawSensorDecodeOptions{
		HalfSize:          false,
		AutoWB:            params.Recipe.WhiteBalance == "auto",
		RebuildHighlights: params.Recipe.Highlights > 0,
	})
	if err != nil {
		return StreamDevelopedRawJPEGResult{}, errors.Join(ErrRenderNotStarted, err)
	}

	ppm, err := newPPMStream(proc.Stdout())
	if err != nil {
		proc.Abort()
		return StreamDevelopedRawJPEGResult{}, errors.Join(ErrRenderNotStarted, err)
	}

	streamImg := newStreamingPPMImage(runCtx, ppm, mathParams)
	bw := bufio.NewWriterSize(rawJPEGWriter(params.Dest, params.SourceExif, params.Metadata, ppm.width, ppm.height), 64*1024)
	encErr := jpeg.Encode(bw, streamImg, &jpeg.Options{Quality: quality})
	if encErr == nil {
		encErr = streamImg.err
	}
	if encErr == nil {
		encErr = bw.Flush()
	}
	if encErr != nil {
		proc.Abort()
		return StreamDevelopedRawJPEGResult{}, encErr
	}
	if err := proc.Wait(); err != nil {
		return StreamDevelopedRawJPEGResult{}, err
	}
	return StreamDevelopedRawJPEGResult{Width: ppm.width, Height: ppm.height, Source: RawDevelopSourceSensor}, nil
}

func streamDevelopedFromEmbedded(
	ctx context.Context,
	params StreamDevelopedRawJPEGParams,
	mathParams RawDevelopMathParams,
	quality int,
) (StreamDevelopedRawJPEGResult, error) {
	decoded, err := DecodeRaw(DecodeRawParams{Ctx: ctx, FS: params.FS, RelPath: params.RelPath})
	if err != nil {
		return StreamDevelopedRawJPEGResult{}, errors.Join(ErrRenderNotStarted, err)
	}
	img := decoded.Upright()
	bounds := img.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	fetch := fetcher(img)

	bw := bufio.NewWriterSize(rawJPEGWriter(params.Dest, params.SourceExif, params.Metadata, w, h), 64*1024)
	banded := &embeddedRawImage{
		ctx:    ctx,
		w:      w,
		h:      h,
		fetch:  fetch,
		params: mathParams,
	}
	encErr := jpeg.Encode(bw, banded, &jpeg.Options{Quality: quality})
	if encErr == nil {
		encErr = ctx.Err()
	}
	if encErr == nil {
		encErr = bw.Flush()
	}
	if encErr != nil {
		return StreamDevelopedRawJPEGResult{}, encErr
	}
	return StreamDevelopedRawJPEGResult{Width: w, Height: h, Source: RawDevelopSourcePreview}, nil
}

// RenderRawParams configures RenderRaw for exporting or downloading a camera RAW photo.
type RenderRawParams struct {
	Ctx              context.Context
	FS               vfs.VFS
	RelPath          string
	RotationQuarters int64
	LongEdge         int
	Format           RenderFormat
	Quality          int
	Metadata         MetadataPolicy
	Dst              io.Writer
}

// RenderRaw renders a camera RAW photo (applying any saved non-destructive
// RawDevelopRecipe, viewer rotation, LongEdge cap, Format, Quality, and EXIF
// MetadataPolicy) onto Dst. Failures before the first byte wrap ErrRenderNotStarted.
func RenderRaw(params RenderRawParams) (RenderResult, error) {
	if params.Format != RenderJPEG && params.Format != RenderPNG {
		return RenderResult{}, fmt.Errorf("%w: cannot encode %q", ErrRenderNotStarted, params.Format)
	}
	ctx := params.Ctx
	if ctx == nil {
		ctx = context.Background()
	}
	recipe, err := SavedRawDevelop(ctx, params.FS, params.RelPath)
	if err != nil {
		return RenderResult{}, errors.Join(ErrRenderNotStarted, err)
	}
	sourceExif := readRawPreviewExif(ctx, params.FS, params.RelPath, params.Metadata)
	quarters := ((params.RotationQuarters % 4) + 4) % 4

	if recipe != nil && quarters == 0 && params.LongEdge <= 0 && params.Format == RenderJPEG {
		quality := params.Quality
		if quality == 0 {
			quality = DefaultRenderQuality
		}
		res, err := StreamDevelopedRawJPEG(StreamDevelopedRawJPEGParams{
			Ctx:        ctx,
			FS:         params.FS,
			RelPath:    params.RelPath,
			Recipe:     *recipe,
			Quality:    quality,
			Metadata:   params.Metadata,
			SourceExif: sourceExif,
			Dest:       params.Dst,
		})
		if err != nil {
			return RenderResult{}, err
		}
		return RenderResult{Width: res.Width, Height: res.Height}, nil
	}

	var img image.Image
	if recipe != nil {
		developed, devErr := DevelopRawImage(DevelopRawImageParams{
			Ctx:     ctx,
			FS:      params.FS,
			RelPath: params.RelPath,
			Recipe:  *recipe,
			MaxSide: params.LongEdge,
		})
		if devErr != nil {
			return RenderResult{}, errors.Join(ErrRenderNotStarted, devErr)
		}
		img = developed.Image
	} else {
		decoded, decErr := DecodeRaw(DecodeRawParams{Ctx: ctx, FS: params.FS, RelPath: params.RelPath})
		if decErr != nil {
			return RenderResult{}, errors.Join(ErrRenderNotStarted, decErr)
		}
		img = decoded.Upright()
		b := img.Bounds()
		if long := max(b.Dx(), b.Dy()); params.LongEdge > 0 && long > params.LongEdge {
			if k := min(long/params.LongEdge, min(b.Dx(), b.Dy())); k >= 2 {
				img = boxReduce(img, k)
				b = img.Bounds()
			}
			img = fitLongEdge(img, uint(b.Dx()), uint(b.Dy()), uint(params.LongEdge))
		}
	}
	if quarters != 0 {
		img = ApplyRotation(img, quarters)
	}
	result := RenderResult{Width: img.Bounds().Dx(), Height: img.Bounds().Dy()}

	var exif []byte
	if len(sourceExif) > 0 && params.Metadata.Valid() {
		exif, _ = RewriteExif(RewriteExifParams{
			Exif: sourceExif, Policy: params.Metadata, Width: result.Width, Height: result.Height,
		})
	}
	if params.Format == RenderPNG {
		dst := params.Dst
		if len(exif) > 0 {
			dst = &insertWriter{w: params.Dst, after: 8 + 25, insert: pngChunk("eXIf", exif)}
		}
		err = png.Encode(dst, img)
	} else {
		quality := params.Quality
		if quality == 0 {
			quality = DefaultRenderQuality
		}
		dst := params.Dst
		if len(exif) > 0 {
			dst = &insertWriter{w: params.Dst, after: 2, insert: jpegApp1(exif)}
		}
		err = jpeg.Encode(dst, onWhite(img), &jpeg.Options{Quality: min(max(quality, 1), 100)})
	}
	if err != nil {
		return RenderResult{}, fmt.Errorf("encode %s: %w", params.Format, err)
	}
	return result, nil
}

func readRawPreviewExif(ctx context.Context, fsys vfs.VFS, relPath string, policy MetadataPolicy) []byte {
	if !policy.Valid() || fsys == nil {
		return nil
	}
	f, err := fsys.Open(ctx, relPath)
	if err != nil {
		return nil
	}
	defer f.Close()
	size, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		return nil
	}
	preview, err := RawPreview(RawPreviewParams{Source: f, Size: size})
	if err != nil {
		return nil
	}
	block, err := ReadExif(preview.Preview, imagemeta.JPEG)
	if err != nil {
		return nil
	}
	return block
}

type embeddedRawImage struct {
	ctx    context.Context
	w, h   int
	fetch  fetchFunc
	params RawDevelopMathParams
}

func (e *embeddedRawImage) ColorModel() color.Model { return color.RGBAModel }
func (e *embeddedRawImage) Bounds() image.Rectangle { return image.Rect(0, 0, e.w, e.h) }
func (e *embeddedRawImage) At(x, y int) color.Color {
	c := e.fetch(x, y)
	r, g, b := ApplyRawDevelopPixel(SRGBToLinear(c.R), SRGBToLinear(c.G), SRGBToLinear(c.B), e.params)
	return color.RGBA{R: r, G: g, B: b, A: 255}
}

func scaledBounds(w, h, maxSide int) (int, int) {
	if maxSide <= 0 {
		return w, h
	}
	long := max(w, h)
	if long <= maxSide {
		return w, h
	}
	pw := max(1, int(math.Round(float64(w)*float64(maxSide)/float64(long))))
	ph := max(1, int(math.Round(float64(h)*float64(maxSide)/float64(long))))
	return pw, ph
}

// RawDevelopStoreState is the stored recipe read from EditStore for a RAW file.
type RawDevelopStoreState struct {
	Recipe    RawDevelopRecipe
	HasRecipe bool
}

// ReadRawDevelop reads the non-destructive RAW development recipe stored beside
// relPath in .quark-originals/<name>.json. Unlike regular photo instructions,
// no duplicate copy of the original RAW file is ever created or required.
func (s *EditStore) ReadRawDevelop(ctx context.Context, fsys vfs.VFS, relPath string) (RawDevelopStoreState, error) {
	p, err := cleanPath(relPath)
	if err != nil {
		return RawDevelopStoreState{}, err
	}
	if !IsRawFile(p) {
		return RawDevelopStoreState{}, ErrNotRawPhoto
	}
	if err := statEditPhoto(ctx, fsys, p); err != nil {
		return RawDevelopStoreState{}, err
	}
	unlock := s.sidecar.Lock(p)
	defer unlock()

	return readRawDevelopLocked(ctx, fsys, p)
}

func readRawDevelopLocked(ctx context.Context, fsys vfs.VFS, p string) (RawDevelopStoreState, error) {
	kept, err := readInstructions(ctx, fsys, p)
	if err != nil || kept.Instructions == nil || kept.Instructions.RawDevelop == nil {
		return RawDevelopStoreState{}, err
	}
	recipe := kept.Instructions.RawDevelop.Normalized()
	if recipe.Validate() != nil || recipe.IsIdentity() {
		return RawDevelopStoreState{}, nil
	}
	return RawDevelopStoreState{
		Recipe:    recipe,
		HasRecipe: true,
	}, nil
}

// WriteRawDevelop saves (or clears when identity) the non-destructive RAW
// development recipe in .quark-originals/<name>.json. The original RAW file is
// never modified.
func (s *EditStore) WriteRawDevelop(
	ctx context.Context,
	fsys vfs.VFS,
	bus *eventbus.Bus,
	serial string,
	relPath string,
	recipe RawDevelopRecipe,
) (RawDevelopStoreState, error) {
	p, err := cleanPath(relPath)
	if err != nil {
		return RawDevelopStoreState{}, err
	}
	if !IsRawFile(p) {
		return RawDevelopStoreState{}, ErrNotRawPhoto
	}
	if err := recipe.Validate(); err != nil {
		return RawDevelopStoreState{}, err
	}
	recipe = recipe.Normalized()

	unlock := s.sidecar.Lock(p)
	defer unlock()

	photo, err := fsys.Stat(ctx, p)
	if err != nil {
		return RawDevelopStoreState{}, notFound(err)
	}
	if photo.IsDir {
		return RawDevelopStoreState{}, ErrNotFound
	}

	instrPath := InstructionsPath(p)
	if recipe.IsIdentity() {
		if err := fsys.Delete(ctx, instrPath, vfs.DeleteOptions{}); err != nil && !errors.Is(err, vfs.ErrNotFound) {
			return RawDevelopStoreState{}, err
		}
		sidecarutil.RemoveIfEmpty(ctx, fsys, path.Dir(instrPath))
		publishChanged(bus, serial, p)
		return RawDevelopStoreState{}, nil
	}

	if err := fsys.MkdirAll(ctx, path.Dir(instrPath)); err != nil {
		return RawDevelopStoreState{}, err
	}
	kept := EditInstructions{
		Photo:      InstructionsPhoto{Size: photo.Size, ModTime: photo.ModTime},
		RawDevelop: &recipe,
	}
	body, err := json.Marshal(kept)
	if err != nil {
		return RawDevelopStoreState{}, err
	}
	if err := fsys.Write(ctx, instrPath, bytes.NewReader(body), vfs.WriteOptions{}); err != nil {
		return RawDevelopStoreState{}, err
	}
	publishChanged(bus, serial, p)
	return RawDevelopStoreState{Recipe: recipe, HasRecipe: true}, nil
}
