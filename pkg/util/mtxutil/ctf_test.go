package mtxutil

// cspell:ignore CTF endsz Glyf glyf hdmx hhea hmtx loca maxp mtxutil Mult NPUSHB ppem PUSHB PUSHW Sfnt startsz VDMX

import (
	"bytes"
	"errors"
	"slices"
	"testing"
)

func TestByteReaderVariableLengthValues(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		in   []byte
		want int
	}{
		{[]byte{252}, 252},
		{[]byte{255, 0}, 253},
		{[]byte{254, 1}, 507},
		{[]byte{253, 0x12, 0x34}, 0x1234},
	} {
		if got := (&byteReader{b: tc.in}).u255(); got != tc.want {
			t.Errorf("255USHORT % x = %d, want %d", tc.in, got, tc.want)
		}
	}
	for _, tc := range []struct {
		in   []byte
		want int
	}{
		{[]byte{249}, 249},
		{[]byte{250, 5}, -5},
		{[]byte{255, 10}, 260},
		{[]byte{250, 254, 0}, -500},
		{[]byte{253, 0xFF, 0xFE}, -2},
	} {
		if got := (&byteReader{b: tc.in}).s255(); got != tc.want {
			t.Errorf("255SHORT % x = %d, want %d", tc.in, got, tc.want)
		}
	}
	r := &byteReader{b: []byte{253, 1}}
	if r.u255(); r.ok() {
		t.Error("a truncated 255USHORT read as whole")
	}
}

func TestDecodeCvt(t *testing.T) {
	t.Parallel()
	// Differences 0, +100, +200, -800, +30500, +1000: one byte, one byte, one
	// byte, a negative pair, a word, a positive pair.
	in := []byte{0, 6, 0, 100, 200, 242, 86, 238, 0x77, 0x24, 251, 48}
	got, err := decodeCvt(in)
	if err != nil {
		t.Fatal(err)
	}
	want := []byte{0, 0, 0, 100, 1, 44, 0xFE, 0x0C, 0x75, 0x30, 0x79, 0x18} // 0 100 300 -500 30000 31000
	if !bytes.Equal(got, want) {
		t.Errorf("cvt = % x, want % x", got, want)
	}
	if _, err := decodeCvt(in[:len(in)-1]); !errors.Is(err, ErrMalformed) {
		t.Errorf("truncated cvt: err = %v", err)
	}
}

// The submission's own example, section 5.3.1.
func TestMagnitudeReader(t *testing.T) {
	t.Parallel()
	m := &magnitudeReader{b: []byte{0x90, 0x48, 0x84}}
	// The example's last bit starts a value the next byte would finish.
	want := []int{0, 0, 0, 0, 1, 1, 0, 1, 1, 0, 1, 0, 0}
	for i, w := range want {
		if got := m.value(); got != w {
			t.Fatalf("value %d = %d, want %d", i, got, w)
		}
	}
	if m.bad {
		t.Error("ran out early")
	}
}

func TestEncodePushes(t *testing.T) {
	t.Parallel()
	got := encodePushes([]int{1, 2, 300, -1, 5})
	want := []byte{0xB1, 1, 2, 0xB9, 0x01, 0x2C, 0xFF, 0xFF, 0xB0, 5}
	if !bytes.Equal(got, want) {
		t.Errorf("pushes = % x, want % x", got, want)
	}
	nine := encodePushes([]int{1, 2, 3, 4, 5, 6, 7, 8, 9})
	if !bytes.Equal(nine[:2], []byte{0x40, 9}) || len(nine) != 11 {
		t.Errorf("nine bytes pushed with % x, want NPUSHB 9", nine)
	}
	many := encodePushes(make([]int, 300))
	if !bytes.Equal(many[:2], []byte{0x40, 255}) || !bytes.Equal(many[257:259], []byte{0x40, 45}) {
		t.Errorf("300 bytes not split into NPUSHB runs of at most 255")
	}
}

// Hop codes repeat the value two back: A X1 Hop3 X2 is A X1 A X2 A, and
// Hop4 X2 X3 is A X2 A X3 A.
func TestInstructionsExpandHopCodes(t *testing.T) {
	t.Parallel()
	s := &glyphStreams{
		glyf:  &byteReader{b: []byte{10, 1}},
		push:  &byteReader{b: []byte{1, 2, 251, 3, 252, 4, 5}},
		code:  &byteReader{b: []byte{0x2B}},
		limit: testLimit,
	}
	got, err := s.instructions(nil)
	if err != nil {
		t.Fatal(err)
	}
	pushes := encodePushes([]int{1, 2, 1, 3, 1, 3, 4, 3, 5, 3})
	want := append([]byte{0, byte(len(pushes) + 1)}, pushes...)
	want = append(want, 0x2B)
	if !bytes.Equal(got, want) {
		t.Errorf("instructions = % x, want % x", got, want)
	}
	for name, push := range map[string][]byte{
		"hop with nothing before it": {251, 1},
		"too few values":             {1, 2, 3},
		"hop past the count":         {1, 2, 3, 4, 5, 6, 7, 252, 1, 1},
	} {
		s := &glyphStreams{glyf: &byteReader{b: []byte{8, 0}}, push: &byteReader{b: push}, code: &byteReader{}, limit: testLimit}
		if _, err := s.instructions(nil); !errors.Is(err, ErrMalformed) {
			t.Errorf("%s: err = %v", name, err)
		}
	}
}

// triangle is a simple CTF glyph: one contour of (0,0) and (100,0) on the
// curve and (50,80) off it, with no instructions.
var triangle = []byte{
	0, 1, // numContours
	2,                // end point of the first contour
	0x01, 0x0B, 0xD6, // flags: dy only, dx only, a two-byte pair off the curve
	0, 100, 49, 79, // dy 0; dx +100; dx -(1+49), dy +(1+79)
	0, 0, // push count, code size
}

// triangleTTF is triangle as TrueType writes it.
var triangleTTF = []byte{
	0, 1, 0, 0, 0, 0, 0, 100, 0, 80, // numContours, bounding box
	0, 2, // end points
	0, 0, // instruction length
	0x31, 0x33, 0x26, // flags
	100, 50, // x
	80, // y
}

func TestGlyphs(t *testing.T) {
	t.Parallel()
	explicit := append([]byte{0x7F, 0xFF, 0, 1, 0xFF, 0xF6, 0xFF, 0xF6, 0, 110, 0, 90}, triangle[2:]...)
	explicitTTF := append([]byte{0, 1, 0xFF, 0xF6, 0xFF, 0xF6, 0, 110, 0, 90}, triangleTTF[10:]...)
	composite := []byte{
		0xFF, 0xFF, 0, 0, 0, 0, 0, 100, 0, 80, // numContours -1, bounding box
		0x00, 0x21, 0, 5, 0, 1, 0, 2, // words, more components; glyph 5; args
		0x01, 0x08, 0, 6, 3, 4, 0x40, 0x00, // scale, instructions; glyph 6; args; scale
	}
	compositeInstructions := []byte{1, 1} // push count, code size
	for _, tc := range []struct {
		name       string
		glyf, want []byte
		push, code []byte
	}{
		{"simple", triangle, triangleTTF, nil, nil},
		{"explicit bounding box", explicit, explicitTTF, nil, nil},
		{"empty", []byte{0, 0}, nil, nil, nil},
		{"composite", append(slices.Clone(composite), compositeInstructions...),
			append(slices.Clone(composite), 0, 3, 0xB0, 7, 0x2B), []byte{7}, []byte{0x2B}},
	} {
		s := &glyphStreams{glyf: &byteReader{b: tc.glyf}, push: &byteReader{b: tc.push}, code: &byteReader{b: tc.code}, limit: testLimit}
		got, err := s.glyph(nil)
		if err != nil {
			t.Errorf("%s: %v", tc.name, err)
			continue
		}
		if !bytes.Equal(got, tc.want) {
			t.Errorf("%s:\n got % x\nwant % x", tc.name, got, tc.want)
		}
		if s.glyf.pos != len(tc.glyf) {
			t.Errorf("%s: read %d of %d bytes", tc.name, s.glyf.pos, len(tc.glyf))
		}
	}
}

func TestBuildGlyfPadsAndLocates(t *testing.T) {
	t.Parallel()
	glyf, loca, err := buildGlyf(slices.Concat(triangle, []byte{0, 0}, triangle), nil, nil, 3, testLimit)
	if err != nil {
		t.Fatal(err)
	}
	padded := (len(triangleTTF) + 3) &^ 3
	if want := []int{0, padded, padded, 2 * padded}; !slices.Equal(loca, want) {
		t.Errorf("loca = %v, want %v", loca, want)
	}
	if len(glyf) != 2*padded {
		t.Errorf("glyf is %d bytes, want %d", len(glyf), 2*padded)
	}
	if _, _, err := buildGlyf(triangle, nil, nil, 2, testLimit); !errors.Is(err, ErrMalformed) {
		t.Errorf("one glyph short: err = %v", err)
	}
	if _, _, err := buildGlyf(slices.Concat(triangle, triangle), nil, nil, 2, 30); !errors.Is(err, ErrTooLarge) {
		t.Errorf("past the limit: err = %v", err)
	}
}

func TestAppendPointsRepeatsFlags(t *testing.T) {
	t.Parallel()
	xs, ys := []int{1, 2, 3, 4, 5}, []int{0, 0, 0, 0, 0}
	on := []bool{true, true, true, true, true}
	got := appendPoints(nil, xs, ys, on)
	want := []byte{0x33 | flagRepeat, 4, 1, 1, 1, 1, 1}
	if !bytes.Equal(got, want) {
		t.Errorf("points = % x, want % x", got, want)
	}
}

// metricsTables are head, maxp, hhea and hmtx for three glyphs at 1000 units
// per em, advancing 500, 600 and (the last metric repeated) 600.
func metricsTables() (head, maxp, hhea, hmtx []byte) {
	head = make([]byte, headMinBytes)
	head[headUnitsPerEm], head[headUnitsPerEm+1] = 0x03, 0xE8
	maxp = []byte{0, 0, 0x50, 0, 0, 3}
	hhea = make([]byte, hheaMinBytes)
	hhea[hheaNumberOfHMetric+1] = 2
	hmtx = []byte{0x01, 0xF4, 0, 0, 0x02, 0x58, 0, 0}
	return
}

func TestDecodeHdmx(t *testing.T) {
	t.Parallel()
	head, maxp, hhea, hmtx := metricsTables()
	// At 10 ppem the predicted widths are 5, 6 and 6; the surprises 0, +1
	// and -1 are the bits 0 100 101.
	in := []byte{0, 0, 0, 1, 0, 0, 0, 8, 10, 7, 0x52}
	got, err := decodeHdmx(in, head, maxp, hhea, hmtx, testLimit)
	if err != nil {
		t.Fatal(err)
	}
	want := []byte{0, 0, 0, 1, 0, 0, 0, 8, 10, 7, 5, 7, 5, 0, 0, 0}
	if !bytes.Equal(got, want) {
		t.Errorf("hdmx = % x, want % x", got, want)
	}
	stored := []byte{0xFF, 0xFF, 0, 1, 0, 0, 0, 8, 10, 7, 5, 7, 5, 0, 0, 0}
	if got, _ := decodeHdmx(stored, head, maxp, hhea, hmtx, testLimit); !bytes.Equal(got, want) {
		t.Errorf("uncompressed hdmx = % x, want % x", got, want)
	}
	if _, err := decodeHdmx(in[:len(in)-1], head, maxp, hhea, hmtx, testLimit); !errors.Is(err, ErrMalformed) {
		t.Errorf("truncated hdmx: err = %v", err)
	}
	if _, err := decodeHdmx([]byte{0, 0, 0xFF, 0xFF, 0x7F, 0, 0, 0}, head, maxp, hhea, hmtx, testLimit); !errors.Is(err, ErrMalformed) {
		t.Errorf("hdmx records past the limit: err = %v", err)
	}
}

func TestDecodeVdmx(t *testing.T) {
	t.Parallel()
	// One ratio, one group of two records. The multipliers predict
	// yMax = ppem and yMin = -((ppem+1)/2); the records are (8, 9, -4) and
	// (10, 10, -6), whose surprises are 0 +1 0 and +1 0 -1.
	in := []byte{
		0, 1, 0, 1, 0, 1, // version, numRecs, numRatios
		1, 1, 1, 1, // ratio
		0, 12, // offset of the first group
		0, 2, 0x08, 0x00, 0x04, 0x00, // recs, yMaxMult, yMinMult
		0x22, 0x0A,
	}
	got, err := decodeVdmx(in, testLimit)
	if err != nil {
		t.Fatal(err)
	}
	want := []byte{
		0, 1, 0, 1, 0, 1, 1, 1, 1, 1, 0, 12,
		0, 2, 8, 10, // recs, startsz, endsz
		0, 8, 0, 9, 0xFF, 0xFC,
		0, 10, 0, 10, 0xFF, 0xFA,
	}
	if !bytes.Equal(got, want) {
		t.Errorf("VDMX =\n% x, want\n% x", got, want)
	}
	if _, err := decodeVdmx(in[:len(in)-1], testLimit); !errors.Is(err, ErrMalformed) {
		t.Errorf("truncated VDMX: err = %v", err)
	}
	if _, err := decodeVdmx(append(slices.Clone(in[:10]), 0, 200), testLimit); !errors.Is(err, ErrMalformed) {
		t.Errorf("VDMX group past the end: err = %v", err)
	}
}

func TestUnRunLength(t *testing.T) {
	t.Parallel()
	// Escape 0xEE: a literal, the escape itself, then five 7s.
	got, err := unRunLength([]byte{0xEE, 1, 0xEE, 0, 0xEE, 5, 7, 2}, 100)
	if err != nil {
		t.Fatal(err)
	}
	if want := []byte{1, 0xEE, 7, 7, 7, 7, 7, 2}; !bytes.Equal(got, want) {
		t.Errorf("run-length = % x, want % x", got, want)
	}
	if _, err := unRunLength([]byte{0xEE, 0xEE, 200, 7}, 100); !errors.Is(err, ErrTooLarge) {
		t.Errorf("run past the limit: err = %v", err)
	}
	if _, err := unRunLength([]byte{0xEE, 0xEE, 5}, 100); !errors.Is(err, ErrMalformed) {
		t.Errorf("truncated run: err = %v", err)
	}
}

func TestBuildSfntRefusesABadDirectory(t *testing.T) {
	t.Parallel()
	for name, b1 := range map[string][]byte{
		"empty":             nil,
		"no tables":         {0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
		"directory cut":     {0, 1, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 'h', 'e', 'a', 'd'},
		"table past end":    slices.Concat([]byte{0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0}, []byte("name"), make([]byte, 4), []byte{0, 0, 0, 28, 0, 0, 1, 0}),
		"glyf without loca": slices.Concat([]byte{0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0}, []byte("glyf"), make([]byte, 12)),
	} {
		if _, err := buildSfnt(b1, nil, nil, testLimit); !errors.Is(err, ErrMalformed) {
			t.Errorf("%s: err = %v", name, err)
		}
	}
}
