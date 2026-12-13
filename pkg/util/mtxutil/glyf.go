package mtxutil

// cspell:ignore bbox CTF Glyf glyf loca mtxutil NPUSHB NPUSHW PUSHB PUSHW

import "encoding/binary"

// CTF glyph markers, and the composite flags that size a component.
const (
	ctfExplicitBBox      = 0x7FFF
	compArgsAreWords     = 0x0001
	compHaveScale        = 0x0008
	compMoreComponents   = 0x0020
	compHaveXYScale      = 0x0040
	compHaveTwoByTwo     = 0x0080
	compHaveInstructions = 0x0100
	maxInstructionBytes  = 0xFFFF
)

// TrueType simple-glyph flags.
const (
	flagOnCurve = 0x01
	flagXShort  = 0x02
	flagYShort  = 0x04
	flagRepeat  = 0x08
	flagXSame   = 0x10
	flagYSame   = 0x20
)

// glyphStreams are the three places a glyph is read from: its outline in
// the CTF 'glyf' table, then its initial push values and its remaining
// instructions, each in a block of its own.
type glyphStreams struct {
	glyf, push, code *byteReader
	limit            int
}

// buildGlyf rebuilds 'glyf' and the glyph offsets 'loca' holds from the CTF
// glyph stream, numGlyphs glyphs one after another.
func buildGlyf(ctf, push, code []byte, numGlyphs, limit int) ([]byte, []int, error) {
	s := &glyphStreams{glyf: &byteReader{b: ctf}, push: &byteReader{b: push}, code: &byteReader{b: code}, limit: limit}
	var out []byte
	loca := make([]int, 0, numGlyphs+1)
	for range numGlyphs {
		loca = append(loca, len(out))
		var err error
		if out, err = s.glyph(out); err != nil {
			return nil, nil, err
		}
		for len(out)%4 != 0 {
			out = append(out, 0)
		}
		if len(out) > limit {
			return nil, nil, ErrTooLarge
		}
	}
	loca = append(loca, len(out))
	return out, loca, nil
}

// glyph appends one glyph in TrueType form to out. A glyph with no contours
// is an empty one, with no data at all.
func (s *glyphStreams) glyph(out []byte) ([]byte, error) {
	r := s.glyf
	numContours := r.i16()
	if !r.ok() {
		return nil, malformed("truncated glyph")
	}
	switch {
	case numContours == 0:
		return out, nil
	case numContours < 0:
		return s.composite(out, numContours)
	case numContours == ctfExplicitBBox:
		numContours = r.i16()
		bbox := r.next(8)
		if numContours < 0 {
			return nil, malformed("glyph contour count")
		}
		return s.simple(out, numContours, bbox)
	default:
		return s.simple(out, numContours, nil)
	}
}

// composite copies a composite glyph's components as they are and adds its
// instructions when it has them.
func (s *glyphStreams) composite(out []byte, numContours int) ([]byte, error) {
	r := s.glyf
	out = binary.BigEndian.AppendUint16(out, uint16(numContours))
	out = append(out, r.next(8)...)
	for {
		flags := r.u16()
		size := 2 + 2 // flags, glyph index
		if flags&compArgsAreWords != 0 {
			size += 4
		} else {
			size += 2
		}
		switch {
		case flags&compHaveScale != 0:
			size += 2
		case flags&compHaveXYScale != 0:
			size += 4
		case flags&compHaveTwoByTwo != 0:
			size += 8
		}
		out = binary.BigEndian.AppendUint16(out, uint16(flags))
		out = append(out, r.next(size-2)...)
		if !r.ok() {
			return nil, malformed("truncated composite glyph")
		}
		if len(out) > s.limit {
			return nil, ErrTooLarge
		}
		if flags&compMoreComponents == 0 {
			if flags&compHaveInstructions != 0 {
				return s.instructions(out)
			}
			return out, nil
		}
	}
}

// simple rebuilds a simple glyph from its contour sizes, its point flags and
// its triplet-coded coordinates. Its bounding box is bbox when the glyph
// carries one, and otherwise the extent of its points.
func (s *glyphStreams) simple(out []byte, numContours int, bbox []byte) ([]byte, error) {
	r := s.glyf
	endPts := make([]int, numContours)
	numPoints := 0
	for i := range endPts {
		v := r.u255()
		if i == 0 {
			numPoints = v + 1
		} else {
			numPoints += v
		}
		endPts[i] = numPoints - 1
		if numPoints > 0xFFFF || !r.ok() {
			return nil, malformed("glyph point count")
		}
	}
	if numContours > 0 && numPoints < 1 {
		return nil, malformed("glyph point count")
	}
	flags := r.next(numPoints)
	xs, ys, on := make([]int, numPoints), make([]int, numPoints), make([]bool, numPoints)
	x, y := 0, 0
	for i, f := range flags {
		dx, dy := triplet(r, f&0x7F)
		x, y = x+dx, y+dy
		xs[i], ys[i], on[i] = x, y, f&0x80 == 0
	}
	if !r.ok() {
		return nil, malformed("truncated glyph outline")
	}

	out = binary.BigEndian.AppendUint16(out, uint16(numContours))
	if bbox != nil {
		out = append(out, bbox...)
	} else {
		var xMin, yMin, xMax, yMax int
		for i := range numPoints {
			if i == 0 || xs[i] < xMin {
				xMin = xs[i]
			}
			if i == 0 || xs[i] > xMax {
				xMax = xs[i]
			}
			if i == 0 || ys[i] < yMin {
				yMin = ys[i]
			}
			if i == 0 || ys[i] > yMax {
				yMax = ys[i]
			}
		}
		for _, v := range [4]int{xMin, yMin, xMax, yMax} {
			out = binary.BigEndian.AppendUint16(out, uint16(v))
		}
	}
	for _, e := range endPts {
		out = binary.BigEndian.AppendUint16(out, uint16(e))
	}
	out, err := s.instructions(out)
	if err != nil {
		return nil, err
	}
	return appendPoints(out, xs, ys, on), nil
}

// triplet reads the rest of one point's triplet, whose flag byte (less its
// on-curve bit) is f, and returns the point's offset from the one before.
// The table is the one MTX section 5.11 gives, which WOFF2 shares.
func triplet(r *byteReader, f byte) (int, int) {
	withSign := func(flag byte, v int) int {
		if flag&1 != 0 {
			return v
		}
		return -v
	}
	fl := int(f)
	switch {
	case fl < 10:
		return 0, withSign(f, (fl&14)<<7+r.u8())
	case fl < 20:
		return withSign(f, ((fl-10)&14)<<7+r.u8()), 0
	case fl < 84:
		b0, b1 := fl-20, r.u8()
		return withSign(f, 1+b0&0x30+b1>>4), withSign(f>>1, 1+(b0&0x0C)<<2+b1&0x0F)
	case fl < 120:
		b0 := fl - 84
		return withSign(f, 1+(b0/12)<<8+r.u8()), withSign(f>>1, 1+((b0%12)>>2)<<8+r.u8())
	case fl < 124:
		b := r.next(3)
		return withSign(f, int(b[0])<<4+int(b[1])>>4), withSign(f>>1, int(b[1]&0x0F)<<8+int(b[2]))
	default:
		b := r.next(4)
		return withSign(f, int(b[0])<<8+int(b[1])), withSign(f>>1, int(b[2])<<8+int(b[3]))
	}
}

// instructions appends a glyph's instruction length and instructions: push
// instructions for its push values, then the rest of its program.
func (s *glyphStreams) instructions(out []byte) ([]byte, error) {
	pushCount, codeSize := s.glyf.u255(), s.glyf.u255()
	values := make([]int, 0, pushCount)
	p := s.push
	for len(values) < pushCount && p.pos < len(p.b) {
		switch p.b[p.pos] {
		case 251, 252: // Hop3Code, Hop4Code: A, X1, A, X2, A[, X3, A]
			hops := 1 + int(p.u8()-251)
			if len(values) < 2 {
				return nil, malformed("push data hop with nothing to repeat")
			}
			a := values[len(values)-2]
			values = append(values, a)
			for range hops {
				values = append(values, p.s255(), a)
			}
		default:
			values = append(values, p.s255())
		}
	}
	if !s.glyf.ok() || !p.ok() || len(values) != pushCount {
		return nil, malformed("truncated push data")
	}
	pushes := encodePushes(values)
	if len(pushes)+codeSize > maxInstructionBytes {
		return nil, malformed("glyph instructions too long")
	}
	out = binary.BigEndian.AppendUint16(out, uint16(len(pushes)+codeSize))
	out = append(out, pushes...)
	out = append(out, s.code.next(codeSize)...)
	if !s.code.ok() {
		return nil, malformed("truncated glyph instructions")
	}
	if len(out) > s.limit {
		return nil, ErrTooLarge
	}
	return out, nil
}

// encodePushes writes TrueType instructions that push values, in order:
// runs of byte-sized values with PUSHB or NPUSHB and the rest with PUSHW or
// NPUSHW.
func encodePushes(values []int) []byte {
	var out []byte
	isByte := func(v int) bool { return v >= 0 && v <= 0xFF }
	for i := 0; i < len(values); {
		bytes := isByte(values[i])
		j := i + 1
		for j < len(values) && j-i < 255 && isByte(values[j]) == bytes {
			j++
		}
		n := j - i
		switch {
		case bytes && n <= 8:
			out = append(out, byte(0xB0+n-1)) // PUSHB[n-1]
		case bytes:
			out = append(out, 0x40, byte(n)) // NPUSHB
		case n <= 8:
			out = append(out, byte(0xB8+n-1)) // PUSHW[n-1]
		default:
			out = append(out, 0x41, byte(n)) // NPUSHW
		}
		for _, v := range values[i:j] {
			if bytes {
				out = append(out, byte(v))
			} else {
				out = binary.BigEndian.AppendUint16(out, uint16(v))
			}
		}
		i = j
	}
	return out
}

// appendPoints writes a simple glyph's flags, run-length coded, then its x
// and y coordinates, each as the shortest delta TrueType allows.
func appendPoints(out []byte, xs, ys []int, on []bool) []byte {
	var flags, xb, yb []byte
	lastFlag, lastAt, repeats := -1, 0, 0
	px, py := 0, 0
	for i := range xs {
		flag := 0
		if on[i] {
			flag |= flagOnCurve
		}
		var dx, dy int
		dx, px = xs[i]-px, xs[i]
		dy, py = ys[i]-py, ys[i]
		flag, xb = appendDelta(flag, xb, dx, flagXShort, flagXSame)
		flag, yb = appendDelta(flag, yb, dy, flagYShort, flagYSame)
		if flag == lastFlag && repeats < 255 {
			if repeats == 0 {
				flags[lastAt] |= flagRepeat
				flags = append(flags, 1)
			} else {
				flags[len(flags)-1]++
			}
			repeats++
			continue
		}
		flags = append(flags, byte(flag))
		lastFlag, lastAt, repeats = flag, len(flags)-1, 0
	}
	out = append(out, flags...)
	out = append(out, xb...)
	return append(out, yb...)
}

func appendDelta(flag int, b []byte, d, short, same int) (int, []byte) {
	switch {
	case d == 0:
		return flag | same, b
	case d > 0 && d <= 0xFF:
		return flag | short | same, append(b, byte(d))
	case d < 0 && d >= -0xFF:
		return flag | short, append(b, byte(-d))
	default:
		return flag, binary.BigEndian.AppendUint16(b, uint16(d))
	}
}
