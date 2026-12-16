package epubutil_test

// cspell:ignore epubutil moby oebps

import (
	"bytes"
	"errors"
	"os"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/epubutil"
)

// checkContents fails when an entry points outside the spine.
func checkContents(t *testing.T, entries []epubutil.ContentsEntry, spine int) {
	t.Helper()
	for _, e := range entries {
		if e.Spine < -1 || e.Spine >= spine || len(e.Title) > epubutil.MaxFieldBytes {
			t.Fatalf("entry %q points at spine %d of %d", e.Title, e.Spine, spine)
		}
		checkContents(t, e.Children, spine)
	}
}

// FuzzOpen reads arbitrary bytes as an EPUB. It must never panic, fail with
// anything but ErrMalformed or ErrTooLarge, or return a book that breaks its
// own bounds.
func FuzzOpen(f *testing.F) {
	f.Add(epub3(f))
	f.Add(epub2(f))
	f.Add(epub2(f, "META-INF/encryption.xml", `<encryption><EncryptedData><EncryptionMethod Algorithm="x"/></EncryptedData></encryption>`))
	f.Add(buildEPUB(f, "META-INF/container.xml", containerXML, "OEBPS/content.opf", guideOPF("cover.xhtml"),
		"OEBPS/cover.xhtml", `<html><img src="img/c.jpg"/></html>`, "OEBPS/img/c.jpg", "x"))
	f.Add(declaringEPUB(f, 1<<30))
	f.Add([]byte("PK\x05\x06" + string(make([]byte, 18))))
	if data, err := os.ReadFile("../../../datalinks/example/data/files/books/moby-dick.epub"); err == nil {
		f.Add(data)
	}
	f.Fuzz(func(t *testing.T, data []byte) {
		b, err := epubutil.Open(bytes.NewReader(data), int64(len(data)))
		if err != nil {
			if !errors.Is(err, epubutil.ErrMalformed) && !errors.Is(err, epubutil.ErrTooLarge) {
				t.Fatalf("an error that is neither malformed nor too large: %v", err)
			}
			return
		}
		if len(b.Spine) > epubutil.MaxSpine || len(b.Metadata.Title) > epubutil.MaxFieldBytes || len(b.Metadata.Authors) > epubutil.MaxAuthors {
			t.Fatalf("a book past its bounds: %d spine items, %d-byte title, %d authors", len(b.Spine), len(b.Metadata.Title), len(b.Metadata.Authors))
		}
		for _, item := range b.Spine {
			if strings.HasPrefix(item.Part, "/") || strings.Contains("/"+item.Part+"/", "/../") {
				t.Fatalf("a spine part outside the package: %q", item.Part)
			}
		}
		if count(b.Contents) > epubutil.MaxContents || depth(b.Contents) > epubutil.MaxContentsDepth {
			t.Fatalf("contents of %d entries, %d deep", count(b.Contents), depth(b.Contents))
		}
		checkContents(t, b.Contents, len(b.Spine))
	})
}

// FuzzReadOPF reads arbitrary bytes as a package document.
func FuzzReadOPF(f *testing.F) {
	f.Add([]byte(epub3OPF))
	f.Add([]byte(epub2OPF))
	f.Add([]byte(guideOPF("cover.xhtml")))
	f.Fuzz(func(t *testing.T, data []byte) {
		m, err := epubutil.ReadOPF(bytes.NewReader(data))
		if err != nil {
			if !errors.Is(err, epubutil.ErrMalformed) && !errors.Is(err, epubutil.ErrTooLarge) {
				t.Fatalf("an error that is neither malformed nor too large: %v", err)
			}
			return
		}
		if len(m.Title) > epubutil.MaxFieldBytes || len(m.Description) > epubutil.MaxDescriptionBytes {
			t.Fatalf("a %d-byte title, a %d-byte description", len(m.Title), len(m.Description))
		}
	})
}
