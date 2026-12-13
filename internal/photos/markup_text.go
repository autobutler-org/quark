package photos

// Text marks (#4641) are drawn in Go Regular, the font in
// golang.org/x/image/font/gofont. quark_widgets bundles the same TTF as its
// GoRegular font family, and TestMarkupTextFontMatchesTheEditors checks the two
// files are the same bytes, so the editor's preview and the Quark's save set
// the same glyphs at the same advances.
//
// A text box has no width to wrap at: each line is what lies between two
// newlines, and a line as long as the photo runs off its edge. The layout is
// the editor's too (PhotoMarkupMark in quark_widgets): line i's baseline sits
// MarkupTextBaseline + i × MarkupTextLineHeight ems below the box's top, its
// first glyph at the box's left, and each glyph after the one before by the
// font's advance, with no kerning, which Go Regular has none of anyway.

import (
	"errors"
	"fmt"
	"math"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"

	"golang.org/x/image/font"
	"golang.org/x/image/font/gofont/goregular"
	"golang.org/x/image/font/sfnt"
	"golang.org/x/image/math/fixed"
)

// MaxMarkupTextRunes bounds how many characters one text mark holds,
// newlines included.
const MaxMarkupTextRunes = 500

// MaxMarkupTextRunesPerEdit bounds how many characters all of one edit's
// text marks hold together, which bounds the outlines a save holds in memory.
const MaxMarkupTextRunesPerEdit = 2000

// MaxMarkupTextLines bounds how many lines one text mark holds.
const MaxMarkupTextLines = 20

// MaxMarkupTextSize bounds a text mark's font size, as a fraction of the
// photo's long side.
const MaxMarkupTextSize = 0.25

// MarkupTextLineHeight is how far apart a text mark's lines are, in ems.
// The quark_widgets PhotoMarkupMark uses the same number.
const MarkupTextLineHeight = 1.2

// MarkupTextBaseline is how far below a text box's top its first line's
// baseline sits, in ems. The quark_widgets PhotoMarkupMark uses the same
// number.
const MarkupTextBaseline = 0.95

// markupFont is Go Regular, parsed once.
var markupFont = sync.OnceValue(func() *sfnt.Font {
	f, err := sfnt.Parse(goregular.TTF)
	if err != nil {
		// The font is compiled in; it cannot fail to parse.
		panic(fmt.Sprintf("photos: parse Go Regular: %v", err))
	}
	return f
})

// validateMarkupText reports whether text at size can be drawn: it says
// something, fits the bounds, and has only characters Go Regular draws, so
// the save shows what the editor did.
func validateMarkupText(text string, size float64) error {
	if math.IsNaN(size) || size <= 0 || size > MaxMarkupTextSize {
		return fmt.Errorf("text size must be above 0 and at most %v", MaxMarkupTextSize)
	}
	if strings.TrimSpace(text) == "" {
		return errors.New("text must say something")
	}
	if !utf8.ValidString(text) {
		return errors.New("text must be UTF-8")
	}
	if n := utf8.RuneCountInString(text); n > MaxMarkupTextRunes {
		return fmt.Errorf("text holds at most %d characters", MaxMarkupTextRunes)
	}
	if strings.Count(text, "\n")+1 > MaxMarkupTextLines {
		return fmt.Errorf("text holds at most %d lines", MaxMarkupTextLines)
	}
	f := markupFont()
	var buf sfnt.Buffer
	for _, r := range text {
		if r == '\n' {
			continue
		}
		if idx, err := f.GlyphIndex(&buf, r); err != nil || idx == 0 || r < ' ' {
			return fmt.Errorf("text cannot draw %q", r)
		}
	}
	return nil
}

// markupTextCoverage is every character Go Regular draws, as inclusive
// ranges of code points, from the space up. The editor keeps the same list,
// photoMarkupTextCoverage in quark_widgets, to drop a character as it is
// typed rather than have the save refuse it.
func markupTextCoverage() [][2]rune {
	f := markupFont()
	var buf sfnt.Buffer
	var ranges [][2]rune
	for r := rune(' '); r <= unicode.MaxRune; r++ {
		if idx, err := f.GlyphIndex(&buf, r); err != nil || idx == 0 {
			continue
		}
		if n := len(ranges); n > 0 && ranges[n-1][1] == r-1 {
			ranges[n-1][1] = r
		} else {
			ranges = append(ranges, [2]rune{r, r})
		}
	}
	return ranges
}

// addText adds the outlines of text's glyphs, set em pixels to the em with
// the top-left of its box at topLeft. Each contour keeps the font's winding,
// so the counter of an "o" stays empty.
func (s *markupShape) addText(text string, topLeft markupVec, em float64) {
	f := markupFont()
	var buf sfnt.Buffer
	// Outlines load in font units, 26.6 fixed point, and scale here, so a
	// glyph is as exact at 9 pixels as at 900.
	upem := fixed.I(int(f.UnitsPerEm()))
	scale := em / float64(upem)
	for i, line := range strings.Split(text, "\n") {
		x := topLeft.x
		y := topLeft.y + em*(MarkupTextBaseline+float64(i)*MarkupTextLineHeight)
		for _, r := range line {
			idx, err := f.GlyphIndex(&buf, r)
			if err != nil {
				continue
			}
			if segs, err := f.LoadGlyph(&buf, idx, upem, nil); err == nil {
				s.addGlyph(segs, markupVec{x, y}, scale)
			}
			if adv, err := f.GlyphAdvance(&buf, idx, upem, font.HintingNone); err == nil {
				x += float64(adv) * scale
			}
		}
	}
}

// addGlyph adds a glyph's contours, its segments scaled by scale and moved
// to origin, its curves flattened into lines.
func (s *markupShape) addGlyph(segs sfnt.Segments, origin markupVec, scale float64) {
	pt := func(p fixed.Point26_6) markupVec {
		return markupVec{origin.x + float64(p.X)*scale, origin.y + float64(p.Y)*scale}
	}
	var contour []markupVec
	flush := func() {
		if len(contour) > 2 {
			s.addPolygon(contour, false)
		}
		contour = nil
	}
	for _, seg := range segs {
		switch seg.Op {
		case sfnt.SegmentOpMoveTo:
			flush()
			contour = append(contour, pt(seg.Args[0]))
		case sfnt.SegmentOpLineTo:
			contour = append(contour, pt(seg.Args[0]))
		case sfnt.SegmentOpQuadTo, sfnt.SegmentOpCubeTo:
			ctrl := []markupVec{contour[len(contour)-1], pt(seg.Args[0]), pt(seg.Args[1])}
			if seg.Op == sfnt.SegmentOpCubeTo {
				ctrl = append(ctrl, pt(seg.Args[2]))
			}
			contour = append(contour, markupFlatten(ctrl)...)
		}
	}
	flush()
}

// markupTextFlatness is how far, in pixels, a flattened glyph curve strays
// from the curve at most.
const markupTextFlatness = 0.1

// markupFlatten is a quadratic or cubic Bézier curve with control points
// ctrl, as the points of a polyline after its start, ending at its end, with
// as few points as keep it within markupTextFlatness of the curve.
func markupFlatten(ctrl []markupVec) []markupVec {
	// How far the control polygon bends: a polyline of n pieces strays at
	// most bend × degree × (degree - 1) / (8 n²) from the curve.
	bend := 0.0
	for i := 2; i < len(ctrl); i++ {
		bend = math.Max(bend, math.Hypot(ctrl[i].x-2*ctrl[i-1].x+ctrl[i-2].x, ctrl[i].y-2*ctrl[i-1].y+ctrl[i-2].y))
	}
	degree := float64(len(ctrl) - 1)
	n := min(max(int(math.Ceil(math.Sqrt(bend*degree*(degree-1)/(8*markupTextFlatness)))), 1), 64)
	out := make([]markupVec, n)
	for k := range out {
		t := float64(k+1) / float64(n)
		// De Casteljau: lerp the control polygon down to one point.
		pts := append([]markupVec(nil), ctrl...)
		for m := len(pts) - 1; m > 0; m-- {
			for i := range m {
				pts[i] = markupVec{pts[i].x + (pts[i+1].x-pts[i].x)*t, pts[i].y + (pts[i+1].y-pts[i].y)*t}
			}
		}
		out[k] = pts[0]
	}
	return out
}

// cspell:ignore sfnt gofont goregular Casteljau lerp upem segs
