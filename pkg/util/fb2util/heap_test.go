//go:build !race

package fb2util_test

import (
	"bufio"
	"encoding/base64"
	"errors"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"runtime/debug"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/pkg/util/fb2util"
)

// TestHundredMegabyteBinaryStreamsWithoutBuffering generates a synthetic FB2
// file in a temp directory containing a 100 MiB base64-encoded <binary>
// picture, and asserts that Open, streaming OpenImage over all 100 MiB, and
// enforcing the default MaxImageBytes cap all keep peak heap strictly bounded.
// It is left out under -race: the reader starts no goroutines, so the detector
// finds nothing and takes over a minute (#5786).
func TestHundredMegabyteBinaryStreamsWithoutBuffering(t *testing.T) {
	if testing.Short() {
		t.Skip("generates a 100 MiB synthetic FB2 fixture")
	}

	const rawPictureBytes = 100 << 20 // 100 MiB raw -> ~133.3 MiB base64

	tmpPath := filepath.Join(t.TempDir(), "huge.fb2")
	f, err := os.Create(tmpPath)
	if err != nil {
		t.Fatal(err)
	}
	bw := bufio.NewWriterSize(f, 256<<10)
	if _, err := bw.WriteString(`<?xml version="1.0" encoding="utf-8"?>` +
		`<FictionBook xmlns:l="http://www.w3.org/1999/xlink">` +
		`<description><title-info><book-title>Huge Picture</book-title><coverpage><image l:href="#huge.png"/></coverpage></title-info></description>` +
		`<body><section><title><p>Chapter 1</p></title><p>Before picture.</p><image l:href="#huge.png" alt="Huge"/></section></body>` +
		`<binary id="huge.png" content-type="image/png">`); err != nil {
		t.Fatal(err)
	}

	// Stream 100 MiB of deterministic bytes directly through base64 into the temp file.
	enc := base64.NewEncoder(base64.StdEncoding, bw)
	chunk := make([]byte, 64<<10)
	for i := range chunk {
		chunk[i] = byte(i * 31)
	}
	for remaining := rawPictureBytes; remaining > 0; {
		n := min(len(chunk), remaining)
		if _, err := enc.Write(chunk[:n]); err != nil {
			t.Fatal(err)
		}
		remaining -= n
	}
	if err := enc.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := bw.WriteString(`</binary></FictionBook>`); err != nil {
		t.Fatal(err)
	}
	if err := bw.Flush(); err != nil {
		t.Fatal(err)
	}
	info, err := f.Stat()
	if err != nil {
		t.Fatal(err)
	}
	size := info.Size()

	// 1. Open must scan the ~134 MiB file without buffering the <binary> node.
	var book *fb2util.Book
	openPeak, openTotal := measureHeap(func() {
		book, err = fb2util.Open(f, size)
	})
	if err != nil {
		t.Fatalf("Open(100 MiB binary): %v", err)
	}
	if book.Cover != "huge.png" {
		t.Fatalf("Cover = %q, want huge.png", book.Cover)
	}
	if openPeak > 16<<20 {
		t.Errorf("Open held %d MiB peak heap on a 100 MiB embedded picture (want <= 16 MiB)", openPeak>>20)
	}
	if openTotal > 32<<20 {
		t.Errorf("Open allocated %d MiB total on a 100 MiB embedded picture (want <= 32 MiB)", openTotal>>20)
	}

	// 2. OpenImage with an explicit cap above 100 MiB must stream all 100 MiB
	// with O(1) peak heap and bounded total allocations.
	var decodedBytes int64
	streamPeak, streamTotal := measureHeap(func() {
		var res fb2util.ImageResult
		res, err = fb2util.OpenImage(fb2util.ImageParams{
			Source:   f,
			Size:     size,
			Book:     book,
			Part:     "huge.png",
			MaxBytes: 128 << 20,
		})
		if err != nil {
			return
		}
		defer res.Reader.Close()
		decodedBytes, err = io.Copy(io.Discard, res.Reader)
	})
	if err != nil {
		t.Fatalf("OpenImage streaming 100 MiB: %v", err)
	}
	if decodedBytes != rawPictureBytes {
		t.Fatalf("decoded %d bytes, want %d", decodedBytes, rawPictureBytes)
	}
	if streamPeak > 16<<20 {
		t.Errorf("OpenImage held %d MiB peak heap decoding 100 MiB (want <= 16 MiB)", streamPeak>>20)
	}
	if streamTotal > 32<<20 {
		t.Errorf("OpenImage allocated %d MiB total decoding 100 MiB (want <= 32 MiB)", streamTotal>>20)
	}

	// 3. OpenImage with default MaxImageBytes (32 MiB) must refuse with ErrTooLarge
	// without buffering the picture.
	var capErr error
	capPeak, _ := measureHeap(func() {
		res, openErr := fb2util.OpenImage(fb2util.ImageParams{
			Source: f,
			Size:   size,
			Book:   book,
			Part:   "huge.png",
		})
		if openErr != nil {
			capErr = openErr
			return
		}
		defer res.Reader.Close()
		_, capErr = io.Copy(io.Discard, res.Reader)
	})
	if !errors.Is(capErr, fb2util.ErrTooLarge) {
		t.Errorf("default cap err = %v, want ErrTooLarge", capErr)
	}
	if capPeak > 16<<20 {
		t.Errorf("capped OpenImage held %d MiB peak heap (want <= 16 MiB)", capPeak>>20)
	}
	_ = f.Close()
}

// measureHeap runs fn and reports the peak live heap above baseline and the
// total bytes allocated during fn.
func measureHeap(fn func()) (peakLive, totalAlloc uint64) {
	defer debug.SetGCPercent(debug.SetGCPercent(10))
	runtime.GC()
	var before, after runtime.MemStats
	runtime.ReadMemStats(&before)
	base := before.HeapAlloc
	var peak atomic.Uint64
	done := make(chan struct{})
	sampled := make(chan struct{})
	go func() {
		defer close(sampled)
		var s runtime.MemStats
		for {
			select {
			case <-done:
				return
			case <-time.After(time.Millisecond):
			}
			runtime.ReadMemStats(&s)
			if s.HeapAlloc > base && s.HeapAlloc-base > peak.Load() {
				peak.Store(s.HeapAlloc - base)
			}
		}
	}()
	fn()
	close(done)
	<-sampled
	runtime.ReadMemStats(&after)
	return peak.Load(), after.TotalAlloc - before.TotalAlloc
}
