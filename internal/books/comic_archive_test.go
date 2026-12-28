package books_test

// cspell:ignore bodgit cbzutil comicinfo rardecode sevenzip ustar solidrar encrar

import (
	"archive/tar"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"hash/crc32"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/books"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
	"github.com/gin-gonic/gin"
	"github.com/nwaples/rardecode/v2"
)

type archiveEntrySpec struct {
	name string
	data []byte
}

// buildCBT creates a standard ustar TAR archive (.cbt) in memory.
func buildCBT(t *testing.T, entries []archiveEntrySpec) []byte {
	t.Helper()
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	for _, e := range entries {
		hdr := &tar.Header{
			Name:     e.name,
			Mode:     0o644,
			Size:     int64(len(e.data)),
			ModTime:  time.Date(2025, 1, 1, 0, 0, 0, 0, time.UTC),
			Typeflag: tar.TypeReg,
		}
		if err := tw.WriteHeader(hdr); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write(e.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// rar5BitWriter writes bits MSB-first into a byte buffer, matching rardecode's
// RAR5 bitReader.
type rar5BitWriter struct {
	buf  []byte
	cur  byte
	bits int
}

func (w *rar5BitWriter) writeBits(val uint32, n int) {
	for i := n - 1; i >= 0; i-- {
		w.cur = (w.cur << 1) | byte((val>>uint(i))&1)
		w.bits++
		if w.bits == 8 {
			w.buf = append(w.buf, w.cur)
			w.cur = 0
			w.bits = 0
		}
	}
}

func (w *rar5BitWriter) finish() ([]byte, int) {
	if w.bits == 0 {
		return w.buf, 8
	}
	validLast := w.bits
	w.buf = append(w.buf, w.cur<<uint(8-w.bits))
	w.cur = 0
	w.bits = 0
	return w.buf, validLast
}

// encodeRAR5LZBlock encodes data as a RAR5 LZ50 block. When withTable is true,
// the block carries a 430-symbol Huffman code length table mapping byte
// literals 0..255 to 8-bit codes. Subsequent files in a solid RAR5 archive set
// withTable=false so decoding them strictly requires the solid decoder state
// initialized by the first file.
func encodeRAR5LZBlock(data []byte, withTable bool) []byte {
	var bw rar5BitWriter
	if withTable {
		// 20 4-bit code lengths for the code-length alphabet:
		// symbol 0 -> length 1 (code 0), symbol 8 -> length 1 (code 1).
		for i := range 20 {
			if i == 0 || i == 8 {
				bw.writeBits(1, 4)
			} else {
				bw.writeBits(0, 4)
			}
		}
		// 430 code lengths (main 306 + offset 64 + low-offset 16 + length 44):
		// literals 0..255 have length 8 (code 1); symbols 256..429 have length 0 (code 0).
		for range 256 {
			bw.writeBits(1, 1)
		}
		for range 430 - 256 {
			bw.writeBits(0, 1)
		}
	}
	for _, b := range data {
		bw.writeBits(uint32(b), 8)
	}
	payload, validLast := bw.finish()
	if len(payload) == 0 {
		payload = []byte{0}
		validLast = 1
	}

	n := len(payload)
	var sizeBytes []byte
	switch {
	case n <= 0xFF:
		sizeBytes = []byte{byte(n)}
	case n <= 0xFFFF:
		sizeBytes = []byte{byte(n), byte(n >> 8)}
	default:
		sizeBytes = []byte{byte(n), byte(n >> 8), byte(n >> 16)}
	}

	flags := byte(0x40) // lastBlock
	if withTable {
		flags |= 0x80 // new Huffman table
	}
	flags |= byte(len(sizeBytes)-1) << 3
	flags |= byte(validLast - 1)

	headerSum := byte(0x5a) ^ flags
	for _, sb := range sizeBytes {
		headerSum ^= sb
	}

	out := make([]byte, 0, 2+len(sizeBytes)+len(payload))
	out = append(out, flags, headerSum)
	out = append(out, sizeBytes...)
	out = append(out, payload...)
	return out
}

func appendRAR5Block(dst *bytes.Buffer, blockType, flags uint64, extra, body, data []byte) {
	var hdr bytes.Buffer
	putUVarint := func(v uint64) {
		var tmp [binary.MaxVarintLen64]byte
		n := binary.PutUvarint(tmp[:], v)
		hdr.Write(tmp[:n])
	}
	if len(extra) > 0 {
		flags |= 0x0001 // block5HasExtra
	}
	if len(data) > 0 {
		flags |= 0x0002 // block5HasData
	}
	putUVarint(blockType)
	putUVarint(flags)
	if len(extra) > 0 {
		putUVarint(uint64(len(extra)))
	}
	if len(data) > 0 {
		putUVarint(uint64(len(data)))
	}
	hdr.Write(body)
	hdr.Write(extra)

	var sized bytes.Buffer
	var szBuf [binary.MaxVarintLen64]byte
	szN := binary.PutUvarint(szBuf[:], uint64(hdr.Len()))
	sized.Write(szBuf[:szN])
	sized.Write(hdr.Bytes())

	var crcBuf [4]byte
	binary.LittleEndian.PutUint32(crcBuf[:], crc32.ChecksumIEEE(sized.Bytes()))
	dst.Write(crcBuf[:])
	dst.Write(sized.Bytes())
	dst.Write(data)
}

// buildSolidRAR5 constructs a genuine compressed solid RAR5 archive (.cbr).
// File 0 initializes the RAR5 LZ50 Huffman tables; files 1..N set file5CompSolid
// and omit the Huffman table so rardecode MUST decompress files 0..N-1 in order.
func buildSolidRAR5(t *testing.T, entries []archiveEntrySpec) []byte {
	t.Helper()
	var buf bytes.Buffer
	buf.WriteString("Rar!\x1a\x07\x01\x00") // RAR5 signature

	// Main archive block with arc5Solid (0x0004).
	appendRAR5Block(&buf, 1, 0, nil, []byte{0x04}, nil)

	for i, e := range entries {
		solid := i > 0
		packed := encodeRAR5LZBlock(e.data, !solid)

		var body bytes.Buffer
		putU := func(v uint64) {
			var tmp [binary.MaxVarintLen64]byte
			n := binary.PutUvarint(tmp[:], v)
			body.Write(tmp[:n])
		}
		putU(0x0004)              // file5HasCRC32
		putU(uint64(len(e.data))) // unpacked size
		putU(0o644)               // attributes
		var crcBuf [4]byte        // CRC32 of unpacked data
		binary.LittleEndian.PutUint32(crcBuf[:], crc32.ChecksumIEEE(e.data))
		body.Write(crcBuf[:])

		compFlags := uint64(1 << 7) // method 1 (RAR5 LZ), algorithm 0, 128 KiB window
		if solid {
			compFlags |= 0x0040 // file5CompSolid
		}
		putU(compFlags)
		putU(1) // Unix host OS
		putU(uint64(len(e.name)))
		body.WriteString(e.name)

		appendRAR5Block(&buf, 2, 0, nil, body.Bytes(), packed)
	}

	// End of archive block.
	appendRAR5Block(&buf, 5, 0, nil, []byte{0x00}, nil)
	return buf.Bytes()
}

// buildEncryptedHeaderRAR5 constructs a header-encrypted RAR5 archive (-hp)
// whose encryption block triggers rardecode.ErrArchiveEncrypted.
func buildEncryptedHeaderRAR5(t *testing.T) []byte {
	t.Helper()
	var buf bytes.Buffer
	buf.WriteString("Rar!\x1a\x07\x01\x00")
	// block5Encrypt = 4: version=0, flags=0, kdfCount=15, 16-byte salt.
	encBody := make([]byte, 0, 19)
	encBody = append(encBody, 0, 0, 15)
	encBody = append(encBody, bytes.Repeat([]byte{0xAB}, 16)...)
	appendRAR5Block(&buf, 4, 0, nil, encBody, nil)
	return buf.Bytes()
}

// buildEncryptedFileRAR5 constructs a RAR5 archive whose headers are readable
// but whose file entry carries a file5ExtraCrypt record (-p), triggering
// rardecode.ErrArchivedFileEncrypted when opened/read.
func buildEncryptedFileRAR5(t *testing.T, name string) []byte {
	t.Helper()
	var buf bytes.Buffer
	buf.WriteString("Rar!\x1a\x07\x01\x00")
	appendRAR5Block(&buf, 1, 0, nil, []byte{0x00}, nil)

	// Extra record: size, type=file5ExtraCrypt(1), ver=0, flags=0, kdf=15, 16-byte salt, 16-byte IV.
	var rec bytes.Buffer
	rec.WriteByte(1) // file5ExtraCrypt
	rec.WriteByte(0) // ver
	rec.WriteByte(0) // flags
	rec.WriteByte(15)
	rec.Write(bytes.Repeat([]byte{0x11}, 16))
	rec.Write(bytes.Repeat([]byte{0x22}, 16))
	var extra bytes.Buffer
	var tmp [binary.MaxVarintLen64]byte
	n := binary.PutUvarint(tmp[:], uint64(rec.Len()))
	extra.Write(tmp[:n])
	extra.Write(rec.Bytes())

	var body bytes.Buffer
	putU := func(v uint64) {
		n := binary.PutUvarint(tmp[:], v)
		body.Write(tmp[:n])
	}
	putU(0) // file flags
	putU(16)
	putU(0o644)
	putU(0) // stored
	putU(1) // unix
	putU(uint64(len(name)))
	body.WriteString(name)

	appendRAR5Block(&buf, 2, 0, extra.Bytes(), body.Bytes(), bytes.Repeat([]byte{0xEE}, 16))
	appendRAR5Block(&buf, 5, 0, nil, []byte{0x00}, nil)
	return buf.Bytes()
}

// buildEncrypted7z constructs a minimal valid 7z archive with an AES-256-SHA256
// encrypted encoded header (coder ID 06 f1 07 01), which bodgit/sevenzip
// rejects with "aes7z: no password set".
func buildEncrypted7z(t *testing.T) []byte {
	t.Helper()
	// 16 bytes of dummy encrypted header stream at offset 0 after the 32-byte signature header.
	encStream := bytes.Repeat([]byte{0x55}, 16)

	// EncodedHeader streamsInfo describing 1 folder with AES7z coder (06 f1 07 01).
	var nextHdr bytes.Buffer
	nextHdr.WriteByte(0x17) // idEncodedHeader
	nextHdr.WriteByte(0x06) // idPackInfo
	nextHdr.WriteByte(0x00) // packPos = 0
	nextHdr.WriteByte(0x01) // numPackStreams = 1
	nextHdr.WriteByte(0x09) // idSize
	nextHdr.WriteByte(0x10) // packSize = 16
	nextHdr.WriteByte(0x00) // idEnd (packInfo)

	nextHdr.WriteByte(0x07) // idUnpackInfo
	nextHdr.WriteByte(0x0b) // idFolder
	nextHdr.WriteByte(0x01) // numFolders = 1
	nextHdr.WriteByte(0x00) // external = 0
	nextHdr.WriteByte(0x01) // numCoders = 1
	// coder flags: idSize=4 | hasAttributes(0x20) = 0x24
	nextHdr.WriteByte(0x24)
	nextHdr.Write([]byte{0x06, 0xf1, 0x07, 0x01}) // AES-256-SHA256 coder ID
	// properties: 3 bytes (p[0]=0x40 sets IV present with 0 cycles, p[1]=0x00 -> salt=0, iv=1, plus 1-byte IV).
	nextHdr.WriteByte(0x03)
	nextHdr.Write([]byte{0x40, 0x00, 0x00})
	nextHdr.WriteByte(0x0c) // idCodersUnpackSize
	nextHdr.WriteByte(0x10) // unpackSize = 16
	nextHdr.WriteByte(0x00) // idEnd (unpackInfo)
	nextHdr.WriteByte(0x00) // idEnd (streamsInfo)

	// 20-byte start header: nextHeaderOffset(8), nextHeaderSize(8), nextHeaderCRC(4).
	var startHdr [20]byte
	binary.LittleEndian.PutUint64(startHdr[0:8], uint64(len(encStream)))
	binary.LittleEndian.PutUint64(startHdr[8:16], uint64(nextHdr.Len()))
	binary.LittleEndian.PutUint32(startHdr[16:20], crc32.ChecksumIEEE(nextHdr.Bytes()))

	var out bytes.Buffer
	out.Write([]byte{'7', 'z', 0xBC, 0xAF, 0x27, 0x1C}) // signature
	out.Write([]byte{0x00, 0x04})                       // version 0.4
	var startCRC [4]byte
	binary.LittleEndian.PutUint32(startCRC[:], crc32.ChecksumIEEE(startHdr[:]))
	out.Write(startCRC[:])
	out.Write(startHdr[:])
	out.Write(encStream)
	out.Write(nextHdr.Bytes())
	return out.Bytes()
}

func loadFixture(t *testing.T, name string) []byte {
	t.Helper()
	data, err := os.ReadFile(filepath.Join("testdata", name))
	if err != nil {
		t.Fatalf("read fixture %s: %v", name, err)
	}
	return data
}

func newCachedReaderHarness(t *testing.T, cache *books.ComicCache) *readerHarness {
	t.Helper()
	store := testkit.NewTempStorage(t)
	h := &readerHarness{t: t, filesDir: store.FilesPath, database: dbtest.NewDB(t), principal: accessutil.System}
	h.engine = testkit.NewTestEngine(
		testkit.WithPrincipalFunc(func(*gin.Context) accessutil.Principal { return h.principal }),
		testkit.WithRouter(books.NewRouter(books.Deps{
			Database:    h.database,
			IOSemaphore: iosemutil.New(),
			Storage:     store.Service,
			VFSRegistry: store.Registry,
			ComicCache:  cache,
		})),
	)
	return h
}

func TestSolidRAR5FixtureIsGenuineSolidArchive(t *testing.T) {
	t.Parallel()
	rarBytes := buildSolidRAR5(t, []archiveEntrySpec{
		{"page1.jpg", []byte("first-page-bytes")},
		{"page2.jpg", []byte("second-page-bytes")},
	})
	rr, err := rardecode.NewReader(bytes.NewReader(rarBytes))
	if err != nil {
		t.Fatalf("rardecode.NewReader: %v", err)
	}
	hdr1, err := rr.Next()
	if err != nil {
		t.Fatalf("Next 1: %v", err)
	}
	got1, err := io.ReadAll(rr)
	if err != nil || string(got1) != "first-page-bytes" {
		t.Fatalf("file 1 = %q, err=%v", got1, err)
	}
	hdr2, err := rr.Next()
	if err != nil {
		t.Fatalf("Next 2: %v", err)
	}
	if !hdr2.Solid {
		t.Errorf("hdr2.Solid = false, want true (hdr1.Solid=%v)", hdr1.Solid)
	}
	got2, err := io.ReadAll(rr)
	if err != nil || string(got2) != "second-page-bytes" {
		t.Fatalf("file 2 = %q, err=%v", got2, err)
	}
}

func TestReadMetadataAndCoverForComicArchives(t *testing.T) {
	t.Parallel()
	comicInfo := []byte(`<ComicInfo>
		<Title>The Seven Seas</Title>
		<Series>Oceanic</Series>
		<Number>7</Number>
		<Writer>Nadia Lin</Writer>
		<Publisher>Deep Press</Publisher>
		<Year>2025</Year>
		<Manga>Yes</Manga>
	</ComicInfo>`)

	cases := []struct {
		name      string
		relPath   string
		format    books.Format
		data      []byte
		wantCover string
		checkBody []byte
	}{
		{
			name:    "solid cbr",
			relPath: "comics/oceanic-7.cbr",
			format:  books.FormatCBR,
			data: buildSolidRAR5(t, []archiveEntrySpec{
				{"ComicInfo.xml", comicInfo},
				{"page10.png", []byte("png-10")},
				{"page2.png", []byte("png-2")},
				{"page1.png", []byte("\x89PNG-cbr-cover")},
				{"notes.txt", []byte("ignored")},
			}),
			wantCover: "page1.png",
			checkBody: []byte("\x89PNG-cbr-cover"),
		},
		{
			name:      "solid cb7",
			relPath:   "comics/oceanic-7.cb7",
			format:    books.FormatCB7,
			data:      loadFixture(t, "sample.cb7"),
			wantCover: "page1.png",
		},
		{
			name:    "tar cbt",
			relPath: "comics/oceanic-7.cbt",
			format:  books.FormatCBT,
			data: buildCBT(t, []archiveEntrySpec{
				{"ComicInfo.xml", comicInfo},
				{"page10.jpg", []byte("jpg-10")},
				{"page2.png", []byte("png-2")},
				{"page1.webp", []byte("RIFF-cbt-cover")},
				{"notes.txt", []byte("ignored")},
			}),
			wantCover: "page1.webp",
			checkBody: []byte("RIFF-cbt-cover"),
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			fsys := vfstest.NewMemVFS("files")
			ctx := context.Background()
			if err := fsys.Write(ctx, tc.relPath, bytes.NewReader(tc.data), vfs.WriteOptions{}); err != nil {
				t.Fatal(err)
			}

			meta, err := books.ReadMetadata(ctx, fsys, tc.relPath)
			if err != nil {
				t.Fatalf("ReadMetadata(%s): %v", tc.relPath, err)
			}
			if meta.Format != tc.format {
				t.Errorf("Format = %q, want %q", meta.Format, tc.format)
			}
			if meta.Title != "The Seven Seas" || meta.SortTitle != "Seven Seas, The" {
				t.Errorf("Title/SortTitle = %q / %q", meta.Title, meta.SortTitle)
			}
			if meta.Series != "Oceanic" || meta.SeriesIndex != 7 {
				t.Errorf("Series = %q #%v", meta.Series, meta.SeriesIndex)
			}
			if len(meta.Authors) != 1 || meta.Authors[0].Name != "Nadia Lin" {
				t.Errorf("Authors = %+v", meta.Authors)
			}
			if meta.PageCount != 3 {
				t.Errorf("PageCount = %d, want 3", meta.PageCount)
			}
			if meta.Cover.Kind != books.CoverPackage || meta.Cover.Path != tc.wantCover {
				t.Errorf("Cover = %+v, want CoverPackage %s", meta.Cover, tc.wantCover)
			}

			coverBytes, err := books.ReadCover(ctx, fsys, tc.relPath, meta.Cover)
			if err != nil {
				t.Fatalf("ReadCover(%s): %v", tc.relPath, err)
			}
			if len(coverBytes) == 0 {
				t.Fatal("cover bytes are empty")
			}
			if tc.checkBody != nil && !bytes.Equal(coverBytes, tc.checkBody) {
				t.Errorf("cover bytes = %q, want %q", coverBytes, tc.checkBody)
			}
		})
	}
}

func TestComicReaderArchiveFormatsManifestPagesAndGrants(t *testing.T) {
	t.Parallel()
	cache := books.NewComicCache(t.TempDir(), 8<<20)
	h := newCachedReaderHarness(t, cache)

	comicInfo := []byte(`<ComicInfo><Title>The Seven Seas</Title><Series>Oceanic</Series><Number>7</Number><Writer>Nadia Lin</Writer><Manga>Yes</Manga></ComicInfo>`)
	h.write("shared/solid.cbr", buildSolidRAR5(t, []archiveEntrySpec{
		{"ComicInfo.xml", comicInfo},
		{"page10.jpg", []byte("cbr-10")},
		{"page2.png", []byte("cbr-2")},
		{"page1.webp", []byte("cbr-1")},
		{"extra.txt", []byte("skip")},
		{"bad.svg", []byte("<svg/>")},
		{"__MACOSX/._page1.jpg", []byte("junk")},
	}))
	h.write("shared/sample.cb7", loadFixture(t, "sample.cb7"))
	h.write("shared/bundle.cbt", buildCBT(t, []archiveEntrySpec{
		{"ComicInfo.xml", comicInfo},
		{"page10.jpg", []byte("cbt-10")},
		{"page2.png", []byte("cbt-2")},
		{"page1.webp", []byte("cbt-1")},
		{"extra.txt", []byte("skip")},
		{"bad.svg", []byte("<svg/>")},
	}))

	cases := []struct {
		path          string
		wantNames     []string
		page1Type     string
		wantPage1Body string
	}{
		{"shared/solid.cbr", []string{"page1.webp", "page2.png", "page10.jpg"}, "image/png", "cbr-2"},
		{"shared/sample.cb7", []string{"page1.png", "page2.png", "page10.png"}, "image/png", ""},
		{"shared/bundle.cbt", []string{"page1.webp", "page2.png", "page10.jpg"}, "image/png", "cbt-2"},
	}

	for _, tc := range cases {
		t.Run(tc.path, func(t *testing.T) {
			w := h.get("comic", "path", tc.path)
			if w.Code != http.StatusOK {
				t.Fatalf("GET /books/comic = %d %s", w.Code, w.Body.String())
			}
			var manifest books.ComicManifestJSON
			if err := json.Unmarshal(w.Body.Bytes(), &manifest); err != nil {
				t.Fatalf("unmarshal manifest: %v", err)
			}
			if manifest.Metadata.Title != "The Seven Seas" || !manifest.RightToLeft {
				t.Errorf("manifest = %+v", manifest)
			}
			gotNames := make([]string, len(manifest.Pages))
			for i, p := range manifest.Pages {
				gotNames[i] = p.Name
			}
			if !slices.Equal(gotNames, tc.wantNames) {
				t.Fatalf("pages = %v, want %v", gotNames, tc.wantNames)
			}

			pw := h.get("comic/page", "path", tc.path, "index", "1")
			if pw.Code != http.StatusOK {
				t.Fatalf("GET /books/comic/page = %d %s", pw.Code, pw.Body.String())
			}
			if tc.wantPage1Body != "" && pw.Body.String() != tc.wantPage1Body {
				t.Errorf("page 1 body = %q, want %q", pw.Body.String(), tc.wantPage1Body)
			}
			if len(pw.Body.Bytes()) == 0 {
				t.Error("page 1 body is empty")
			}
			for hdr, want := range map[string]string{
				"Content-Type":            tc.page1Type,
				"X-Content-Type-Options":  "nosniff",
				"Content-Security-Policy": "default-src 'none'; sandbox",
			} {
				if got := pw.Header().Get(hdr); got != want {
					t.Errorf("%s = %q, want %q", hdr, got, want)
				}
			}

			if ow := h.get("comic/page", "path", tc.path, "index", "3"); ow.Code != http.StatusNotFound {
				t.Errorf("out-of-range page = %d, want 404", ow.Code)
			}
		})
	}

	// Books app grant allows reading .cbr, .cb7, .cbt; Docs-only grant is refused.
	h.principal = h.user("reader", "shared", authutil.AppBooks)
	for _, p := range []string{"shared/solid.cbr", "shared/sample.cb7", "shared/bundle.cbt"} {
		if w := h.get("comic", "path", p); w.Code != http.StatusOK {
			t.Errorf("Books user GET comic %s = %d, want 200", p, w.Code)
		}
		if w := h.get("comic/page", "path", p, "index", "0"); w.Code != http.StatusOK {
			t.Errorf("Books user GET page %s = %d, want 200", p, w.Code)
		}
	}

	h.principal = h.user("docsOnly", "shared", authutil.AppDocs)
	for _, p := range []string{"shared/solid.cbr", "shared/sample.cb7", "shared/bundle.cbt"} {
		if w := h.get("comic", "path", p); w.Code != http.StatusNotFound {
			t.Errorf("Docs user GET comic %s = %d, want 404", p, w.Code)
		}
	}
}

func TestComicReaderEncryptedArchivesReturnProtectedRefusal(t *testing.T) {
	t.Parallel()
	cache := books.NewComicCache(t.TempDir(), 4<<20)
	h := newCachedReaderHarness(t, cache)

	h.write("comics/header-locked.cbr", buildEncryptedHeaderRAR5(t))
	h.write("comics/file-locked.cbr", buildEncryptedFileRAR5(t, "page1.jpg"))
	h.write("comics/locked.cb7", buildEncrypted7z(t))
	h.write("comics/corrupt.cbr", []byte("not a rar archive"))

	for _, p := range []string{"comics/header-locked.cbr", "comics/file-locked.cbr", "comics/locked.cb7"} {
		t.Run(p, func(t *testing.T) {
			refusal(t, h.get("comic", "path", p), books.RefusalProtected)
			refusal(t, h.get("comic/page", "path", p, "index", "0"), books.RefusalProtected)
		})
	}
	refusal(t, h.get("comic", "path", "comics/corrupt.cbr"), books.RefusalMalformed)
}

func TestComicCacheLRUEvictionByteCapAndSingleflight(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	fsys := vfstest.NewMemVFS("files")

	// Each comic has 4 KiB of page data + ~200 B manifest (~4.3 KiB total).
	// A 10 KiB cap fits 2 comics comfortably but MUST evict LRU when a 3rd arrives.
	const capBytes int64 = 10 << 10
	pageData := func(tag byte) []byte { return bytes.Repeat([]byte{tag}, 4096) }

	writeComic := func(rel string, data []byte) vfs.FileInfo {
		t.Helper()
		if err := fsys.Write(ctx, rel, bytes.NewReader(data), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
		info, err := fsys.Stat(ctx, rel)
		if err != nil {
			t.Fatal(err)
		}
		return info
	}

	infoA := writeComic("a.cbr", buildSolidRAR5(t, []archiveEntrySpec{{"01.jpg", pageData('A')}}))
	infoB := writeComic("b.cbr", buildSolidRAR5(t, []archiveEntrySpec{{"01.jpg", pageData('B')}}))
	infoC := writeComic("c.cbr", buildSolidRAR5(t, []archiveEntrySpec{{"01.jpg", pageData('C')}}))
	infoBig := writeComic("big.cbr", buildSolidRAR5(t, []archiveEntrySpec{{"01.jpg", bytes.Repeat([]byte{'X'}, 12<<10)}}))

	cacheDir := t.TempDir()
	cache := books.NewComicCache(cacheDir, capBytes)

	readPage := func(rel string, info vfs.FileInfo, idx int) []byte {
		t.Helper()
		res, err := cache.OpenPage(ctx, fsys, "", rel, info, idx)
		if err != nil {
			t.Fatalf("OpenPage(%s, %d): %v", rel, idx, err)
		}
		defer func() { _ = res.Reader.Close() }()
		b, err := io.ReadAll(res.Reader)
		if err != nil {
			t.Fatalf("read page(%s, %d): %v", rel, idx, err)
		}
		return b
	}

	// Load A then B; both fit under cap.
	if got := readPage("a.cbr", infoA, 0); !bytes.Equal(got, pageData('A')) {
		t.Fatal("unexpected page bytes for A")
	}
	if got := readPage("b.cbr", infoB, 0); !bytes.Equal(got, pageData('B')) {
		t.Fatal("unexpected page bytes for B")
	}
	if cache.Extractions() != 2 {
		t.Fatalf("Extractions = %d, want 2", cache.Extractions())
	}
	if cache.TotalBytes() > capBytes || len(cache.CachedKeys()) != 2 {
		t.Fatalf("TotalBytes=%d (cap=%d), keys=%d", cache.TotalBytes(), capBytes, len(cache.CachedKeys()))
	}

	// Touch A so B becomes least recently read.
	_ = readPage("a.cbr", infoA, 0)
	if cache.Extractions() != 2 {
		t.Fatalf("reading cached A should not re-extract; Extractions = %d", cache.Extractions())
	}

	// Load C: must evict B (LRU) while keeping A (MRU) and C, respecting capBytes.
	if got := readPage("c.cbr", infoC, 0); !bytes.Equal(got, pageData('C')) {
		t.Fatal("unexpected page bytes for C")
	}
	if cache.TotalBytes() > capBytes {
		t.Fatalf("TotalBytes = %d exceeds cap %d", cache.TotalBytes(), capBytes)
	}
	if cache.Extractions() != 3 {
		t.Fatalf("Extractions = %d, want 3", cache.Extractions())
	}

	// A must still be a cache hit (Extractions stays 3).
	_ = readPage("a.cbr", infoA, 0)
	if cache.Extractions() != 3 {
		t.Fatalf("A was evicted instead of LRU B; Extractions = %d", cache.Extractions())
	}

	// B was evicted, so reading B re-extracts (Extractions becomes 4) and evicts C.
	_ = readPage("b.cbr", infoB, 0)
	if cache.Extractions() != 4 {
		t.Fatalf("expected B to re-extract after eviction; Extractions = %d", cache.Extractions())
	}
	if cache.TotalBytes() > capBytes {
		t.Fatalf("TotalBytes = %d exceeds cap %d after B re-insert", cache.TotalBytes(), capBytes)
	}

	// A comic larger than the entire cache cap streams directly without breaching cap.
	if got := readPage("big.cbr", infoBig, 0); len(got) != 12<<10 {
		t.Fatalf("oversized comic page len = %d, want %d", len(got), 12<<10)
	}
	if cache.TotalBytes() > capBytes {
		t.Fatalf("TotalBytes = %d exceeds cap %d after oversized comic", cache.TotalBytes(), capBytes)
	}

	// Singleflight: 10 concurrent page requests for a fresh multi-page solid comic
	// must trigger exactly ONE extraction pass.
	multiEntries := make([]archiveEntrySpec, 10)
	for i := range 10 {
		multiEntries[i] = archiveEntrySpec{
			name: fmt.Sprintf("page%02d.jpg", i+1),
			data: []byte(fmt.Sprintf("concurrent-page-%02d", i)),
		}
	}
	infoMulti := writeComic("multi.cbr", buildSolidRAR5(t, multiEntries))
	sfCache := books.NewComicCache(t.TempDir(), 4<<20)

	var wg sync.WaitGroup
	errs := make(chan error, 10)
	for i := range 10 {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			res, err := sfCache.OpenPage(ctx, fsys, "", "multi.cbr", infoMulti, idx)
			if err != nil {
				errs <- err
				return
			}
			defer func() { _ = res.Reader.Close() }()
			got, err := io.ReadAll(res.Reader)
			if err != nil {
				errs <- err
				return
			}
			want := fmt.Sprintf("concurrent-page-%02d", idx)
			if string(got) != want {
				errs <- fmt.Errorf("page %d = %q, want %q", idx, got, want)
			}
		}(i)
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Fatal(err)
	}
	if got := sfCache.Extractions(); got != 1 {
		t.Errorf("concurrent singleflight Extractions = %d, want 1", got)
	}
}

func TestComicReader300PageSolidForwardReadNeverReExtracts(t *testing.T) {
	t.Parallel()
	const numPages = 300

	rarEntries := make([]archiveEntrySpec, numPages)
	tarEntries := make([]archiveEntrySpec, numPages)
	for i := range numPages {
		payload := bytes.Repeat([]byte(fmt.Sprintf("P%03d", i+1)), 64) // 256 bytes/page
		name := fmt.Sprintf("page%03d.jpg", i+1)
		rarEntries[i] = archiveEntrySpec{name: name, data: payload}
		tarEntries[i] = archiveEntrySpec{name: name, data: payload}
	}

	cases := []struct {
		name      string
		path      string
		data      []byte
		checkPage func(t *testing.T, idx int, body []byte)
	}{
		{
			name: "300-page solid RAR (.cbr)",
			path: "comics/long300.cbr",
			data: buildSolidRAR5(t, rarEntries),
			checkPage: func(t *testing.T, idx int, body []byte) {
				want := bytes.Repeat([]byte(fmt.Sprintf("P%03d", idx+1)), 64)
				if !bytes.Equal(body, want) {
					t.Fatalf("page %d mismatch", idx)
				}
			},
		},
		{
			name: "300-page solid 7z (.cb7)",
			path: "comics/long300.cb7",
			data: loadFixture(t, "solid300.cb7"),
			checkPage: func(t *testing.T, idx int, body []byte) {
				if !bytes.HasPrefix(body, []byte("\x89PNG\r\n\x1a\n")) {
					t.Fatalf("page %d is not a valid PNG (%d bytes)", idx, len(body))
				}
			},
		},
		{
			name: "300-page tar (.cbt)",
			path: "comics/long300.cbt",
			data: buildCBT(t, tarEntries),
			checkPage: func(t *testing.T, idx int, body []byte) {
				want := bytes.Repeat([]byte(fmt.Sprintf("P%03d", idx+1)), 64)
				if !bytes.Equal(body, want) {
					t.Fatalf("page %d mismatch", idx)
				}
			},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			cache := books.NewComicCache(t.TempDir(), 32<<20)
			h := newCachedReaderHarness(t, cache)
			h.write(tc.path, tc.data)

			tManifest := time.Now()
			mw := h.get("comic", "path", tc.path)
			if mw.Code != http.StatusOK {
				t.Fatalf("GET /books/comic = %d %s", mw.Code, mw.Body.String())
			}
			manifestDur := time.Since(tManifest)
			var manifest books.ComicManifestJSON
			if err := json.Unmarshal(mw.Body.Bytes(), &manifest); err != nil {
				t.Fatalf("unmarshal manifest: %v", err)
			}
			if len(manifest.Pages) != numPages {
				t.Fatalf("page count = %d, want %d", len(manifest.Pages), numPages)
			}
			if got := cache.Extractions(); got != 1 {
				t.Fatalf("after manifest Extractions = %d, want 1", got)
			}

			tRead := time.Now()
			for i := range numPages {
				pw := h.get("comic/page", "path", tc.path, "index", fmt.Sprintf("%d", i))
				if pw.Code != http.StatusOK {
					t.Fatalf("page %d = %d %s", i, pw.Code, pw.Body.String())
				}
				tc.checkPage(t, i, pw.Body.Bytes())
			}
			readDur := time.Since(tRead)

			if got := cache.Extractions(); got != 1 {
				t.Fatalf("after reading all %d pages Extractions = %d, want 1 (no re-extraction)", numPages, got)
			}
			t.Logf("%s: manifest+extract=%v, read all %d pages=%v (avg %v/page)",
				tc.name, manifestDur, numPages, readDur, readDur/numPages)
		})
	}
}

func TestListBooksIncludesAllComicFormatsAndComicFilter(t *testing.T) {
	t.Parallel()
	l := newLibrary(t)
	l.write("novel.epub")
	l.write("manual.pdf")

	cbz := buildCBZ(t, map[string][]byte{
		"ComicInfo.xml": []byte(`<ComicInfo><Title>Alpha CBZ</Title><Writer>Alice</Writer></ComicInfo>`),
		"01.jpg":        []byte("cover-cbz"),
	})
	cbr := buildSolidRAR5(t, []archiveEntrySpec{
		{"ComicInfo.xml", []byte(`<ComicInfo><Title>Bravo CBR</Title><Writer>Bob</Writer></ComicInfo>`)},
		{"01.jpg", []byte("cover-cbr")},
	})
	cb7 := loadFixture(t, "sample.cb7")
	cbt := buildCBT(t, []archiveEntrySpec{
		{"ComicInfo.xml", []byte(`<ComicInfo><Title>Delta CBT</Title><Writer>Dana</Writer></ComicInfo>`)},
		{"01.jpg", []byte("cover-cbt")},
	})

	for name, data := range map[string][]byte{
		"alpha.cbz": cbz,
		"bravo.cbr": cbr,
		"gamma.cb7": cb7,
		"delta.cbt": cbt,
	} {
		if err := os.WriteFile(filepath.Join(l.filesDir, name), data, 0o644); err != nil {
			t.Fatal(err)
		}
	}
	l.backfill()

	var all []books.BookJSON
	l.get("/api/v1/books", &all)
	if len(all) != 6 {
		t.Fatalf("all books = %d, want 6", len(all))
	}

	var comics []books.BookJSON
	l.get("/api/v1/books?format=comic", &comics)
	if len(comics) != 4 {
		t.Fatalf("format=comic returned %d books, want 4: %+v", len(comics), comics)
	}
	formats := make([]string, len(comics))
	for i, c := range comics {
		formats[i] = c.Format
		if !c.HasCover {
			t.Errorf("comic %s (%s) HasCover = false, want true", c.RelPath, c.Format)
		}
	}
	slices.Sort(formats)
	if !slices.Equal(formats, []string{"cb7", "cbr", "cbt", "cbz"}) {
		t.Errorf("comic formats = %v, want [cb7 cbr cbt cbz]", formats)
	}

	for _, fmtName := range []string{"cbz", "cbr", "cb7", "cbt"} {
		var filtered []books.BookJSON
		l.get("/api/v1/books?format="+fmtName, &filtered)
		if len(filtered) != 1 || filtered[0].Format != fmtName {
			t.Errorf("format=%s returned %+v, want 1 %s book", fmtName, filtered, fmtName)
		}
	}
}
