package books_test

// cspell:ignore epubutil mobiutil palmdb palmdoc exth fdst indx tagx idxt kf8 filepos recindex pagebreak mbp azw

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"path"
	"testing"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

var (
	kindleCoverJPEG = []byte{0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00, 0x01}
	kindleInlinePNG = []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n', 0, 0, 0, 0}
)

// buildTestKindleMOBI builds a minimal valid MOBI6 book with two chapters,
// EXTH metadata, cover image (record 2), inline image (record 3), and optional
// encryptionType.
func buildTestKindleMOBI(title, author string, encryptionType uint16) []byte {
	html := `<html><body><h1>Opening</h1><p>Call me Kindle reader.</p><p><img recindex="00002" alt="Chart"/></p><mbp:pagebreak/><h2>Second</h2><p>Another searchable whale paragraph.</p></body></html>`

	const mobiHdrLen = 248
	hdr := make([]byte, 16+mobiHdrLen)
	binary.BigEndian.PutUint16(hdr[0:2], 1) // uncompressed
	binary.BigEndian.PutUint32(hdr[4:8], uint32(len(html)))
	binary.BigEndian.PutUint16(hdr[8:10], 1) // 1 text record
	binary.BigEndian.PutUint16(hdr[10:12], 4096)
	binary.BigEndian.PutUint16(hdr[12:14], encryptionType)

	copy(hdr[16:20], "MOBI")
	binary.BigEndian.PutUint32(hdr[20:24], mobiHdrLen)
	binary.BigEndian.PutUint32(hdr[24:28], 2)
	binary.BigEndian.PutUint32(hdr[28:32], 65001) // UTF-8
	binary.BigEndian.PutUint32(hdr[36:40], 6)
	binary.BigEndian.PutUint32(hdr[108:112], 2) // firstImageIndex = record 2
	binary.BigEndian.PutUint32(hdr[112:116], 0xFFFFFFFF)
	binary.BigEndian.PutUint32(hdr[128:132], 0x40) // EXTH present
	binary.BigEndian.PutUint32(hdr[244:248], 0xFFFFFFFF)

	var exth bytes.Buffer
	exth.WriteString("EXTH")
	exth.Write(make([]byte, 8))
	writeEXTH := func(typ uint32, val []byte) {
		var rh [8]byte
		binary.BigEndian.PutUint32(rh[0:4], typ)
		binary.BigEndian.PutUint32(rh[4:8], uint32(8+len(val)))
		exth.Write(rh[:])
		exth.Write(val)
	}
	var coverOff [4]byte
	binary.BigEndian.PutUint32(coverOff[:], 0) // cover = firstImageIndex + 0
	writeEXTH(503, []byte(title))
	writeEXTH(100, []byte(author))
	writeEXTH(524, []byte("en"))
	writeEXTH(201, coverOff[:])
	for exth.Len()%4 != 0 {
		exth.WriteByte(0)
	}
	eb := exth.Bytes()
	binary.BigEndian.PutUint32(eb[4:8], uint32(len(eb)))
	binary.BigEndian.PutUint32(eb[8:12], 4)
	hdr = append(hdr, eb...)

	records := [][]byte{hdr, []byte(html), kindleCoverJPEG, kindleInlinePNG}
	var pdb [78]byte
	copy(pdb[0:32], "TestKindle")
	copy(pdb[60:64], "BOOK")
	copy(pdb[64:68], "MOBI")
	binary.BigEndian.PutUint16(pdb[76:78], uint16(len(records)))

	var out bytes.Buffer
	out.Write(pdb[:])
	off := uint32(78 + len(records)*8 + 2)
	for i, rec := range records {
		var e [8]byte
		binary.BigEndian.PutUint32(e[0:4], off)
		e[7] = byte(i)
		out.Write(e[:])
		off += uint32(len(rec))
	}
	out.Write([]byte{0, 0})
	for _, rec := range records {
		out.Write(rec)
	}
	return out.Bytes()
}

func TestKindleMetadataCoverAndFindBooks(t *testing.T) {
	t.Parallel()
	mobi := buildTestKindleMOBI("The Kindle Chronicle", "Ursula K. Le Guin", 0)
	locked := buildTestKindleMOBI("Locked Kindle", "Store DRM", 2)

	fsys := vfstest.NewMemVFS("files")
	ctx := context.Background()
	for p, data := range map[string][]byte{
		"books/chronicle.mobi": mobi,
		"books/edition.azw3":   mobi,
		"books/legacy.azw":     mobi,
		"books/locked.mobi":    locked,
		"books/readme.txt":     []byte("not a book"),
	} {
		if dir := path.Dir(p); dir != "." {
			if err := fsys.MkdirAll(ctx, dir); err != nil {
				t.Fatal(err)
			}
		}
		if err := fsys.Write(ctx, p, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}

	found, err := books.FindBooks(context.Background(), books.FindBooksParams{FS: fsys})
	if err != nil {
		t.Fatalf("FindBooks: %v", err)
	}
	if len(found.Books) != 4 {
		t.Fatalf("FindBooks found %d books, want 4 (%+v)", len(found.Books), found.Books)
	}

	// Metadata & cover extraction for .mobi and .azw3.
	m, err := books.ReadMetadata(context.Background(), fsys, "books/chronicle.mobi")
	if err != nil {
		t.Fatalf("ReadMetadata(.mobi): %v", err)
	}
	if m.Format != books.FormatMOBI || m.Title != "The Kindle Chronicle" || m.SortTitle != "Kindle Chronicle, The" ||
		len(m.Authors) != 1 || m.Authors[0].Name != "Ursula K. Le Guin" || m.Language != "en" ||
		m.Cover.Kind != books.CoverPackage || m.Cover.Path != "img/1.jpg" {
		t.Errorf("ReadMetadata(.mobi) = %+v", m)
	}
	cover, err := books.ReadCover(context.Background(), fsys, "books/chronicle.mobi", m.Cover)
	if err != nil || !bytes.Equal(cover, kindleCoverJPEG) {
		t.Fatalf("ReadCover(.mobi) = (%x, %v), want kindleCoverJPEG", cover, err)
	}

	azw3Meta, err := books.ReadMetadata(context.Background(), fsys, "books/edition.azw3")
	if err != nil || azw3Meta.Format != books.FormatAZW3 {
		t.Fatalf("ReadMetadata(.azw3) = (%+v, %v), want FormatAZW3", azw3Meta, err)
	}

	// Encrypted Kindle keeps its unencrypted title but exposes no cover.
	lockedMeta, err := books.ReadMetadata(context.Background(), fsys, "books/locked.mobi")
	if err != nil || lockedMeta.Title != "Locked Kindle" || lockedMeta.Cover.Kind != books.CoverNone {
		t.Fatalf("ReadMetadata(locked.mobi) = (%+v, %v)", lockedMeta, err)
	}
}

func TestReaderKindleEndpointsAndProtection(t *testing.T) {
	t.Parallel()
	h := newReaderHarness(t)
	h.write("library/tale.mobi", buildTestKindleMOBI("Kindle Tale", "Jane Austen", 0))
	h.write("library/tale.azw3", buildTestKindleMOBI("AZW3 Tale", "Jane Austen", 0))
	h.write("library/locked.azw", buildTestKindleMOBI("DRM Tale", "Store", 2))
	h.write("library/broken.mobi", []byte("not a kindle file"))

	// Manifest, chapter NDJSON, inline image part, and search work for .mobi & .azw3.
	for _, p := range []string{"library/tale.mobi", "library/tale.azw3"} {
		m := h.manifest(p)
		if len(m.Spine) != 2 || !m.HasCover || m.Cover != "img/1.jpg" || m.Unreadable != nil {
			t.Fatalf("%s manifest = %+v", p, m)
		}

		w := h.get("chapter", "path", p, "index", "0")
		if w.Code != http.StatusOK || w.Header().Get("Content-Type") != "application/x-ndjson" {
			t.Fatalf("%s chapter 0 = %d %v", p, w.Code, w.Header())
		}
		var types []string
		sc := bufio.NewScanner(w.Body)
		for sc.Scan() {
			var line struct {
				Type string `json:"type"`
			}
			if err := json.Unmarshal(sc.Bytes(), &line); err != nil {
				t.Fatal(err)
			}
			types = append(types, line.Type)
		}
		if len(types) < 3 || types[0] != "meta" || types[len(types)-1] != "end" {
			t.Errorf("%s chapter 0 lines = %v", p, types)
		}

		w = h.get("part", "path", p, "part", "img/2.png")
		if w.Code != http.StatusOK || !bytes.Equal(w.Body.Bytes(), kindleInlinePNG) ||
			w.Header().Get("Content-Type") != "image/png" ||
			w.Header().Get("X-Content-Type-Options") != "nosniff" {
			t.Errorf("%s part img/2.png = %d %x %v", p, w.Code, w.Body.Bytes(), w.Header())
		}

		res := h.search(p, "whale", "")
		if len(res.Hits) != 1 || res.Hits[0].Locator.Spine != 1 {
			t.Errorf("%s search('whale') = %+v, want 1 hit in spine 1", p, res)
		}
	}

	// Protected Kindle book: manifest reports unreadable.code == "protected",
	// and chapter/part/search return 422 with code == "protected".
	lockedManifest := h.manifest("library/locked.azw")
	if lockedManifest.Metadata.Title != "DRM Tale" || lockedManifest.Unreadable == nil || lockedManifest.Unreadable.Code != books.RefusalProtected {
		t.Errorf("locked manifest = %+v", lockedManifest)
	}
	refusal(t, h.get("chapter", "path", "library/locked.azw", "index", "0"), books.RefusalProtected)
	refusal(t, h.get("part", "path", "library/locked.azw", "part", "img/1.jpg"), books.RefusalProtected)
	refusal(t, h.get("search", "path", "library/locked.azw", "q", "whale"), books.RefusalProtected)

	// Malformed Kindle book returns 422 with code == "malformed".
	refusal(t, h.get("manifest", "path", "library/broken.mobi"), books.RefusalMalformed)
	refusal(t, h.get("chapter", "path", "library/broken.mobi", "index", "0"), books.RefusalMalformed)

	// Account granted Books without Files can read shared Kindle books.
	h.principal = h.user("kindle-reader", "library", authutil.AppBooks)
	if w := h.get("manifest", "path", "library/tale.mobi"); w.Code != http.StatusOK {
		t.Errorf("books-only user manifest = %d %s", w.Code, w.Body.String())
	}
}
