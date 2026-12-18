package mobiutil_test

// cspell:ignore epubutil mobiutil palmdb palmdoc exth huff cdic fdst indx

import (
	"bytes"
	"encoding/binary"
	"errors"
	"runtime"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/mobiutil"
)

// allocated reports heap bytes allocated while running fn.
func allocated(fn func()) uint64 {
	runtime.GC()
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	fn()
	runtime.ReadMemStats(&after)
	return after.TotalAlloc - before.TotalAlloc
}

func TestMalformedHugeRecordCountFailsWithoutAllocating(t *testing.T) {
	// A 128-byte file whose PalmDB header claims 65,535 records.
	data := make([]byte, 128)
	copy(data[60:64], "BOOK")
	copy(data[64:68], "MOBI")
	binary.BigEndian.PutUint16(data[76:78], 65535)

	var err error
	got := allocated(func() {
		_, err = mobiutil.Open(bytes.NewReader(data), int64(len(data)))
	})
	if !errors.Is(err, mobiutil.ErrTooLarge) && !errors.Is(err, mobiutil.ErrMalformed) {
		t.Fatalf("Open err = %v, want ErrTooLarge or ErrMalformed", err)
	}
	if got > 256<<10 {
		t.Errorf("refusing a header declaring 65,535 records allocated %d bytes", got)
	}
}

func TestMalformedHugeTextLengthAndRecordSizeFailsWithoutAllocating(t *testing.T) {
	for _, tc := range []struct {
		name       string
		textLength uint32
		recordSize uint16
	}{
		{"1 GiB textLength", 1 << 30, 4096},
		{"65535 recordSize", 1024, 65535},
	} {
		t.Run(tc.name, func(t *testing.T) {
			hdr := buildMOBIHeaderRecord(headerOpts{
				compression:     1,
				textLength:      tc.textLength,
				textRecordCount: 1,
				recordSize:      tc.recordSize,
			})
			data := buildPalmDB("Huge", [][]byte{hdr, []byte("x")})
			var err error
			got := allocated(func() {
				_, err = mobiutil.Open(bytes.NewReader(data), int64(len(data)))
			})
			if !errors.Is(err, mobiutil.ErrTooLarge) && !errors.Is(err, mobiutil.ErrMalformed) {
				t.Fatalf("Open err = %v, want ErrTooLarge or ErrMalformed", err)
			}
			if got > 256<<10 {
				t.Errorf("refusing %s allocated %d bytes", tc.name, got)
			}
		})
	}
}

func TestMalformedHugeEXTHAndFDSTFailWithoutAllocating(t *testing.T) {
	t.Run("huge EXTH count", func(t *testing.T) {
		hdr := buildMOBIHeaderRecord(headerOpts{
			compression:     1,
			textLength:      4,
			textRecordCount: 1,
			exth:            []exthEntry{exthString(503, "ok")},
		})
		// Find "EXTH" and overwrite its recordCount with 0x7FFFFFFF.
		idx := bytes.Index(hdr, []byte("EXTH"))
		binary.BigEndian.PutUint32(hdr[idx+8:idx+12], 0x7FFFFFFF)
		data := buildPalmDB("BadEXTH", [][]byte{hdr, []byte("test")})

		var err error
		got := allocated(func() {
			_, err = mobiutil.Open(bytes.NewReader(data), int64(len(data)))
		})
		if !errors.Is(err, mobiutil.ErrTooLarge) && !errors.Is(err, mobiutil.ErrMalformed) {
			t.Fatalf("Open err = %v, want ErrTooLarge or ErrMalformed", err)
		}
		if got > 256<<10 {
			t.Errorf("refusing huge EXTH count allocated %d bytes", got)
		}
	})

	t.Run("huge FDST flow count", func(t *testing.T) {
		fdst := make([]byte, 12)
		copy(fdst[0:4], "FDST")
		binary.BigEndian.PutUint32(fdst[4:8], 12)
		binary.BigEndian.PutUint32(fdst[8:12], 0x7FFFFFFF)
		hdr := buildMOBIHeaderRecord(headerOpts{
			compression:     1,
			textLength:      4,
			textRecordCount: 1,
			fileVersion:     8,
			fdstOffset:      2,
			fdstCount:       1,
		})
		data := buildPalmDB("BadFDST", [][]byte{hdr, []byte("test"), fdst})

		var err error
		got := allocated(func() {
			_, err = mobiutil.Open(bytes.NewReader(data), int64(len(data)))
		})
		if !errors.Is(err, mobiutil.ErrTooLarge) && !errors.Is(err, mobiutil.ErrMalformed) {
			t.Fatalf("Open err = %v, want ErrTooLarge or ErrMalformed", err)
		}
		if got > 256<<10 {
			t.Errorf("refusing huge FDST count allocated %d bytes", got)
		}
	})
}

func TestPalmDOCDecompressionBombIsRefused(t *testing.T) {
	// 1 literal 'A' followed by 500 back-references of length 10, dist 1 => 5001 bytes > 4096 recordSize.
	var bomb bytes.Buffer
	bomb.WriteByte('A')
	for range 500 {
		// dist=1, len=10 (7+3): 0x8000 | (1<<3) | 7 = 0x800F
		bomb.Write([]byte{0x80, 0x0F})
	}
	hdr := buildMOBIHeaderRecord(headerOpts{
		compression:     2,
		textLength:      6000,
		textRecordCount: 1,
		recordSize:      4096,
	})
	data := buildPalmDB("Bomb", [][]byte{hdr, bomb.Bytes()})
	if _, err := mobiutil.Open(bytes.NewReader(data), int64(len(data))); !errors.Is(err, mobiutil.ErrTooLarge) {
		t.Fatalf("Open(bomb) err = %v, want ErrTooLarge", err)
	}
}

func TestHuffRecursiveCycleIsRefused(t *testing.T) {
	// Construct a CDIC where entry 0 recursively invokes entry 0 via 1-bit code '1'.
	huffRec, cdicRec, _ := buildHuffCDIC("x")
	// Overwrite CDIC entry 0: isFinal=0, byteLen=1, payload=0x80 (bit '1' -> entry 0!).
	// Entry 0 sits right after the 16-byte CDIC header + 258*2 offset table.
	entry0Pos := 16 + int(binary.BigEndian.Uint16(cdicRec[16:18]))
	binary.BigEndian.PutUint16(cdicRec[entry0Pos:entry0Pos+2], 1) // isFinal=0, len=1
	cdicRec[entry0Pos+2] = 0x80

	hdr := buildMOBIHeaderRecord(headerOpts{
		compression:     17480,
		textLength:      10,
		textRecordCount: 1,
		recordSize:      4096,
		huffOffset:      2,
		huffCount:       2,
	})
	data := buildPalmDB("Cycle", [][]byte{hdr, {0x80}, huffRec, cdicRec})
	if _, err := mobiutil.Open(bytes.NewReader(data), int64(len(data))); !errors.Is(err, mobiutil.ErrMalformed) {
		t.Fatalf("Open(huff cycle) err = %v, want ErrMalformed", err)
	}
}

func TestMetadataFieldsAreCapped(t *testing.T) {
	long := strings.Repeat("é", mobiutil.MaxFieldBytes)
	exth := []exthEntry{
		exthString(503, long),
		exthString(524, long),
		exthString(103, strings.Repeat("word ", 2000)),
	}
	for range mobiutil.MaxAuthors + 5 {
		exth = append(exth, exthString(100, long), exthString(104, long))
	}
	hdr := buildMOBIHeaderRecord(headerOpts{
		compression:     1,
		textLength:      4,
		textRecordCount: 1,
		exth:            exth,
	})
	data := buildPalmDB("Capped", [][]byte{hdr, []byte("<p/>")})
	b, err := mobiutil.Open(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatalf("Open: %v", err)
	}
	m := b.Metadata
	if len(m.Title) > mobiutil.MaxFieldBytes ||
		len(m.Language) > mobiutil.MaxLanguageBytes ||
		len(m.Description) > mobiutil.MaxDescriptionBytes ||
		len(m.Authors) != mobiutil.MaxAuthors ||
		len(m.Identifiers) != mobiutil.MaxAuthors ||
		len(m.Authors[0].Name) > mobiutil.MaxFieldBytes {
		t.Fatalf("bounds broken: title=%d lang=%d desc=%d authors=%d ids=%d",
			len(m.Title), len(m.Language), len(m.Description), len(m.Authors), len(m.Identifiers))
	}
}
