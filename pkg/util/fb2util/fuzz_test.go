package fb2util_test

import (
	"bytes"
	"io"
	"os"
	"path/filepath"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/docreadutil"
	"github.com/autobutler-org/quark/pkg/util/fb2util"
)

func FuzzParseFB2(f *testing.F) {
	if raw, err := os.ReadFile(filepath.Join("testdata", "sample.fb2")); err == nil {
		f.Add(raw)
		f.Add(wrapZip(f, "sample.fb2", raw))
	}
	f.Add([]byte(`<FictionBook><body><section><title><p>T</p></title><p>hi</p></section></body></FictionBook>`))
	f.Add([]byte(`<?xml version="1.0" encoding="windows-1251"?><FictionBook><body name="notes"><section id="n1"><p>note</p></section></body></FictionBook>`))
	f.Add([]byte(`<FictionBook><body><section><![CDATA[hello]]]></section></body><binary id="a.png" content-type="image/png">AAAA</binary></FictionBook>`))
	f.Add([]byte(`not xml at all`))

	f.Fuzz(func(t *testing.T, data []byte) {
		if len(data) > 1<<20 {
			return
		}
		src := bytes.NewReader(data)
		book, err := fb2util.Open(src, int64(len(data)))
		if err != nil {
			return
		}
		for i := range min(len(book.Spine), 8) {
			_, _ = fb2util.WriteChapter(fb2util.ChapterParams{
				Source: src,
				Size:   int64(len(data)),
				Book:   book,
				Spine:  i,
				Out:    io.Discard,
				Limits: docreadutil.Limits{MaxBlocks: 256, MaxOutputBytes: 64 << 10},
			})
		}
		for _, img := range book.Images[:min(len(book.Images), 4)] {
			res, err := fb2util.OpenImage(fb2util.ImageParams{
				Source:   src,
				Size:     int64(len(data)),
				Book:     book,
				Part:     img.Part,
				MaxBytes: 64 << 10,
			})
			if err == nil {
				_, _ = io.Copy(io.Discard, res.Reader)
				_ = res.Reader.Close()
			}
		}
	})
}
