package mobiutil_test

// cspell:ignore epubutil mobiutil palmdb palmdoc exth huff cdic fdst indx kf8

import (
	"bytes"
	"encoding/binary"
	"errors"
	"io"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
	"github.com/autobutler-org/quark/pkg/util/mobiutil"
)

func checkContents(t *testing.T, entries []epubutil.ContentsEntry, spine int) {
	t.Helper()
	for _, e := range entries {
		if e.Spine < -1 || e.Spine >= spine || len(e.Title) > mobiutil.MaxFieldBytes {
			t.Fatalf("entry %q points at spine %d of %d", e.Title, e.Spine, spine)
		}
		checkContents(t, e.Children, spine)
	}
}

// FuzzOpen feeds arbitrary bytes as a Kindle book (.mobi/.azw3/.azw). It must
// never panic, only return ErrMalformed/ErrTooLarge/ErrProtected on failure,
// honor every package bound, and safely stream chapter 0 when open succeeds.
func FuzzOpen(f *testing.F) {
	// Valid fixtures across all modes.
	f.Add(buildSyntheticMOBI6(1, false))
	f.Add(buildSyntheticMOBI6(2, false))
	f.Add(buildSyntheticMOBI6(17480, false))
	f.Add(buildSyntheticMOBI6(2, true))
	f.Add(buildSyntheticAZW3(1, false))
	f.Add(buildSyntheticAZW3(2, false))
	f.Add(buildSyntheticAZW3(2, true))
	f.Add(buildSyntheticComboMOBIAndKF8())

	// Malformed PalmDB / MOBI / EXTH / HUFF / INDX seeds.
	f.Add([]byte{})
	f.Add([]byte("not a kindle book"))
	hugeRecs := make([]byte, 128)
	copy(hugeRecs[60:64], "BOOK")
	copy(hugeRecs[64:68], "MOBI")
	binary.BigEndian.PutUint16(hugeRecs[76:78], 65535)
	f.Add(hugeRecs)

	badEXTH := buildMOBIHeaderRecord(headerOpts{
		compression: 1, textLength: 4, textRecordCount: 1,
		exth: []exthEntry{exthString(503, "x")},
	})
	if idx := bytes.Index(badEXTH, []byte("EXTH")); idx >= 0 {
		binary.BigEndian.PutUint32(badEXTH[idx+4:idx+8], 0xFFFFFFFF)
	}
	f.Add(buildPalmDB("BadEXTH", [][]byte{badEXTH, []byte("test")}))

	f.Fuzz(func(t *testing.T, data []byte) {
		r := bytes.NewReader(data)
		b, err := mobiutil.Open(r, int64(len(data)))
		if err != nil {
			if !errors.Is(err, mobiutil.ErrMalformed) && !errors.Is(err, mobiutil.ErrTooLarge) && !errors.Is(err, mobiutil.ErrProtected) {
				t.Fatalf("unexpected error kind: %v", err)
			}
			return
		}
		if len(b.Spine) > mobiutil.MaxSpine || len(b.Metadata.Title) > mobiutil.MaxFieldBytes || len(b.Metadata.Authors) > mobiutil.MaxAuthors {
			t.Fatalf("book past bounds: spine=%d title=%d authors=%d", len(b.Spine), len(b.Metadata.Title), len(b.Metadata.Authors))
		}
		checkContents(t, b.Contents, len(b.Spine))
		if !b.Protected && len(b.Spine) > 0 {
			_, _ = mobiutil.WriteChapter(mobiutil.ChapterParams{
				Source: r,
				Size:   int64(len(data)),
				Book:   b,
				Spine:  0,
				Out:    io.Discard,
			})
		}
		if !b.Protected && b.Cover != "" {
			if img, err := mobiutil.OpenImage(mobiutil.ImageParams{
				Source: r, Size: int64(len(data)), Book: b, Part: b.Cover,
			}); err == nil {
				_, _ = io.Copy(io.Discard, img.Reader)
				_ = img.Reader.Close()
			}
		}
	})
}
