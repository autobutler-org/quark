package photos

import (
	"io"
	"math"
)

// Auto-fix (#4197) sets the editor's own levels from the photo's histogram,
// with classic, deterministic math: no model, no network. It moves nothing a
// person cannot move in the Levels panel, so the result is a starting point
// that the sliders carry on from.
//
// The photo is first averaged onto a grid at most autoSampleSide on its
// long side, as a preview is. Transparent pixels are left out. Then:
//
//  1. Gray-world white balance. Each channel's mean m_c is brought to the
//     mean of the three, m̄, by that channel's level gamma
//     γ_c = ln(m_c) / ln(m̄), held to 1/autoMaxBalanceGamma to
//     autoMaxBalanceGamma. A photo whose darkest or brightest channel mean
//     is within autoMinMean of black or white is left unbalanced.
//  2. Auto levels. The balanced pixels' Rec. 709 luma, in 256 bins, gives
//     the black point, the bin below which autoClip of the pixels fall, and
//     the white point, the bin above which autoClip fall. Black is at most
//     autoMaxBlack and white at least autoMinWhite, so a dark or a bright
//     photo is not stretched into noise.
//  3. A gentle midtone curve. The levels' gamma is the square root of the
//     gamma that would bring the leveled mean luma to one half, held to
//     1/autoMaxMidGamma to autoMaxMidGamma.
//
// The balance goes into the red, green and blue levels and the levels and
// gamma into the RGB level, which the renderer applies in that order. A
// black point within autoSnap of 0, a white point within it of 1 and a gamma
// within it of 1 change nothing anyone would see, so they are left at that.
// Every value is rounded to autoPrecision, so floating-point noise between
// machines cannot move a result. A photo whose mean luma is within
// autoMinMean of black or white is too dark or too bright to judge, and
// gets nothing. docs/architecture/photo-edits.md writes the
// same numbers; a change here is a change there.
const (
	// autoSampleSide is the long side, in pixels, the histogram is read at.
	autoSampleSide = 256
	// autoClip is the share of pixels auto levels lets clip at each end.
	autoClip = 0.005
	// autoMaxBlack is the highest black point auto levels sets.
	autoMaxBlack = 0.25
	// autoMinWhite is the lowest white point auto levels sets.
	autoMinWhite = 0.75
	// autoMaxBalanceGamma bounds each channel's white balance gamma.
	autoMaxBalanceGamma = 1.25
	// autoMinMean is how near black or white a channel's or the luma's mean
	// can be before the photo is too dark or too bright to balance, level or
	// lift.
	autoMinMean = 0.02
	// autoSnap is how near its identity a value is left at the identity.
	autoSnap = 0.01
	// autoMidTarget is the mean luma the midtone curve moves toward.
	autoMidTarget = 0.5
	// autoMaxMidGamma bounds the midtone gamma.
	autoMaxMidGamma = 1.5
	// autoPrecision is the step every value is rounded to.
	autoPrecision = 1000
)

// AutoAdjustParams reads a photo for auto-fix.
type AutoAdjustParams struct {
	// Source is the photo. It is read from the start, more than once.
	Source io.ReadSeeker
	// Name is the photo's file name, which names its metadata format.
	Name string
}

// AutoAdjust decodes the photo and returns the adjustments auto-fix chooses
// for it: levels only, every slider 0. A photo already balanced and spanning
// its range gets adjustments that change nothing.
func AutoAdjust(params AutoAdjustParams) (Adjustments, error) {
	photo, err := Decode(params.Source, params.Name)
	if err != nil {
		return Adjustments{}, err
	}
	return autoFix(photo), nil
}

// autoFix is auto-fix's adjustments for p, as the comment on the constants
// above describes.
func autoFix(p *LoadedPhoto) Adjustments {
	pixels := autoSample(p)
	if len(pixels) == 0 {
		return Adjustments{}
	}
	n := len(pixels)

	// 1. Gray-world white balance.
	var sum [3]int
	for _, c := range pixels {
		for i := range sum {
			sum[i] += int(c[i])
		}
	}
	var means [3]float64
	for i := range means {
		means[i] = float64(sum[i]) / float64(n) / 255
	}
	if l := luma(means[0], means[1], means[2]); l < autoMinMean || l > 1-autoMinMean {
		return Adjustments{}
	}
	gray := (means[0] + means[1] + means[2]) / 3
	gammas := [3]float64{1, 1, 1}
	if min(means[0], means[1], means[2]) >= autoMinMean && max(means[0], means[1], means[2]) <= 1-autoMinMean {
		for i, m := range means {
			gammas[i] = autoGamma(math.Log(m)/math.Log(gray), autoMaxBalanceGamma)
		}
	}
	var tables [3][256]int
	for i, g := range gammas {
		for v := range tables[i] {
			tables[i][v] = int(math.Round(255 * math.Pow(float64(v)/255, 1/g)))
		}
	}

	// 2. Auto levels, from the balanced luma's histogram, in integers.
	var hist [256]int
	for _, c := range pixels {
		r, g, b := tables[0][c[0]], tables[1][c[1]], tables[2][c[2]]
		hist[(2126*r+7152*g+722*b+5000)/10000]++
	}
	clip := int(math.Round(autoClip * float64(n)))
	black, white := 0, 255
	for cum := 0; black < 255; black++ {
		if cum += hist[black]; cum > clip {
			break
		}
	}
	for cum := 0; white > 0; white-- {
		if cum += hist[white]; cum > clip {
			break
		}
	}
	level := Level{
		Black: autoSnapTo(autoRound(min(float64(black)/255, autoMaxBlack)), 0),
		White: autoSnapTo(autoRound(max(float64(white)/255, autoMinWhite)), 1),
		Gamma: 1,
	}

	// 3. The midtone gamma, from the leveled mean luma.
	leveled := 0.0
	for v, count := range hist {
		leveled += float64(count) * clamp01((float64(v)/255-level.Black)/(level.White-level.Black))
	}
	if mean := leveled / float64(n); mean >= autoMinMean && mean <= 1-autoMinMean {
		level.Gamma = autoGamma(math.Sqrt(math.Log(mean)/math.Log(autoMidTarget)), autoMaxMidGamma)
	}

	var adj Adjustments
	if !levelIsIdentity(&level) {
		adj.Levels.RGB = &level
	}
	for i, dst := range []**Level{&adj.Levels.Red, &adj.Levels.Green, &adj.Levels.Blue} {
		if gammas[i] != 1 {
			*dst = &Level{Black: 0, White: 1, Gamma: gammas[i]}
		}
	}
	return adj
}

// autoSample is the photo's upright pixels averaged onto a grid at most
// autoSampleSide on its long side, straight rather than premultiplied, the transparent ones
// left out.
func autoSample(p *LoadedPhoto) [][3]uint8 {
	w, h := p.Size()
	sw, sh := w, h
	if long := max(w, h); long > autoSampleSide {
		sw = max(1, int(math.Round(float64(w)*autoSampleSide/float64(long))))
		sh = max(1, int(math.Round(float64(h)*autoSampleSide/float64(long))))
	}
	pixels := make([][3]uint8, 0, sw*sh)
	for y := range sh {
		for x := range sw {
			c := boxAverage(p, x*w/sw, max((x+1)*w/sw, x*w/sw+1), y*h/sh, max((y+1)*h/sh, y*h/sh+1))
			if c.A == 0 {
				continue
			}
			a := int(c.A)
			pixels = append(pixels, [3]uint8{
				uint8(min((int(c.R)*255+a/2)/a, 255)),
				uint8(min((int(c.G)*255+a/2)/a, 255)),
				uint8(min((int(c.B)*255+a/2)/a, 255)),
			})
		}
	}
	return pixels
}

// autoGamma is g held to 1/limit to limit, rounded, and snapped to 1.
func autoGamma(g, limit float64) float64 {
	return autoSnapTo(autoRound(min(max(g, 1/limit), limit)), 1)
}

// autoSnapTo is identity when v is within autoSnap of it, and v otherwise.
func autoSnapTo(v, identity float64) float64 {
	if math.Abs(v-identity) < autoSnap {
		return identity
	}
	return v
}

// autoRound is v rounded to autoPrecision.
func autoRound(v float64) float64 { return math.Round(v*autoPrecision) / autoPrecision }
