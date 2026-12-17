// cspell:ignore trak xffmoov tref tkhd mdia mdhd hdlr minf stbl stts stsz stsc stco udta chpl ebml isom

package playback_test

import (
	"encoding/binary"
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/playback"
)

// u32 is n as four big-endian bytes.
func u32(n uint32) string { return string(binary.BigEndian.AppendUint32(nil, n)) }

// fullBox is a box with version 0 and no flags before body.
func fullBox(name string, body ...string) string {
	return box(name, append([]string{"\x00\x00\x00\x00"}, body...)...)
}

// textSample is a QuickTime text sample holding title.
func textSample(title string) string {
	return string(binary.BigEndian.AppendUint16(nil, uint16(len(title)))) + title
}

// mp4WithChapterTrack is an MP4 whose video track names a text track as its
// chapters: one sample a title, starting a minute apart (timescale 1000), the
// samples in one chunk in mdat ahead of moov. chpl, when not empty, is a Nero
// chapter list added to moov/udta.
func mp4WithChapterTrack(chpl string, titles ...string) string {
	ftyp := box("ftyp", "isom\x00\x00\x00\x00isom")
	var samples, sizes string
	for _, title := range titles {
		sample := textSample(title)
		samples += sample
		sizes += u32(uint32(len(sample)))
	}
	mdat := box("mdat", samples)
	chunk := uint32(len(ftyp) + 8)
	tkhd := func(id uint32) string { return fullBox("tkhd", u32(0)+u32(0)+u32(id)+strings.Repeat("\x00", 68)) }
	video := box("trak", tkhd(1), box("tref", box("chap", u32(2))))
	stbl := box("stbl",
		fullBox("stts", u32(1)+u32(uint32(len(titles)))+u32(60_000)),
		fullBox("stsz", u32(0)+u32(uint32(len(titles)))+sizes),
		fullBox("stsc", u32(1)+u32(1)+u32(uint32(len(titles)))+u32(1)),
		fullBox("stco", u32(1)+u32(chunk)),
	)
	text := box("trak", tkhd(2), box("mdia",
		fullBox("mdhd", u32(0)+u32(0)+u32(1000)+u32(0)+"\x00\x00\x00\x00"),
		fullBox("hdlr", u32(0)+"text"+strings.Repeat("\x00", 12)),
		box("minf", stbl),
	))
	moov := []string{video, text}
	if chpl != "" {
		moov = append(moov, box("udta", box("chpl", chpl)))
	}
	return ftyp + mdat + box("moov", moov...)
}

// neroList is a version 0 Nero chapter list body holding titles a minute apart.
func neroList(titles ...string) string {
	list := "\x00\x00\x00\x00" + string(rune(len(titles)))
	for i, title := range titles {
		list += string(binary.BigEndian.AppendUint64(nil, uint64(i)*60*10_000_000)) + string(rune(len(title))) + title
	}
	return list
}

// ebml is a Matroska element: id's bytes, an eight-byte size, then body.
func ebml(id uint32, body ...string) string {
	idBytes := strings.TrimLeft(u32(id), "\x00")
	b := strings.Join(body, "")
	size := binary.BigEndian.AppendUint64(nil, uint64(len(b)))
	size[0] = 0x01
	return idBytes + string(size) + b
}

// ebmlUint is an unsigned integer element.
func ebmlUint(id uint32, v uint64) string {
	return ebml(id, string(binary.BigEndian.AppendUint64(nil, v)))
}

// atom is a ChapterAtom starting at seconds and titled title, with extra
// elements after.
func atom(seconds uint64, title string, extra ...string) string {
	return ebml(0xB6, append([]string{
		ebmlUint(0x91, seconds*1_000_000_000),
		ebml(0x80, ebml(0x85, title), ebml(0x437C, "eng")),
	}, extra...)...)
}

// matroskaFixture's chapters: a hidden edition, then the default one with a
// hidden atom, a disabled atom and a sub-chapter, which are all left out.
var matroskaFixture = ebml(0x1043A770,
	ebml(0x45B9, ebmlUint(0x45BD, 1), atom(1, "Hidden edition")),
	ebml(0x45B9,
		ebmlUint(0x45DB, 1),
		atom(0, "Opening"),
		atom(330, "The Heist", atom(400, "Sub-chapter")),
		atom(500, "Hidden", ebmlUint(0x98, 1)),
		atom(600, "Disabled", ebmlUint(0x4598, 0)),
	),
)

// mkvHeader is an EBML header naming the matroska doc type.
var mkvHeader = ebml(0x1A45DFA3, ebml(0x4282, "matroska"))

// mkvWithChapters is a Matroska file holding chapters ahead of its cluster.
func mkvWithChapters(chapters string) string {
	return mkvHeader + ebml(0x18538067, ebml(0x1549A966, "info"), chapters, ebml(0x1F43B675, strings.Repeat("\x00", 64)))
}

// mkvChaptersAtEnd is a Matroska file whose chapters come after its clusters,
// found through the SeekHead.
func mkvChaptersAtEnd(chapters string) string {
	clusters := ebml(0x1F43B675, strings.Repeat("\x00", 64)) + ebml(0x1F43B675, strings.Repeat("\x00", 64))
	// The SeekHead's own length does not depend on the position it holds.
	seekHead := func(pos uint64) string {
		return ebml(0x114D9B74, ebml(0x4DBB, ebml(0x53AB, "\x10\x43\xA7\x70"), ebmlUint(0x53AC, pos)))
	}
	pos := uint64(len(seekHead(0)) + len(clusters))
	return mkvHeader + ebml(0x18538067, seekHead(pos), clusters, chapters)
}

// readEmbedded reads body's embedded chapters, failing the test on an error.
func readEmbedded(t *testing.T, body string) []string {
	t.Helper()
	chapters, err := playback.ContainerChapters{}.ReadEmbeddedChapters(strings.NewReader(body), int64(len(body)))
	if err != nil || chapters == nil {
		t.Fatalf("ReadEmbeddedChapters = %v, %v", chapters, err)
	}
	titles := []string{}
	for _, c := range chapters {
		titles = append(titles, c.Title)
	}
	return titles
}

func TestReadEmbeddedChapters_Formats(t *testing.T) {
	for name, tc := range map[string]struct {
		body string
		want string
	}{
		"mp4 chapter track":          {mp4WithChapterTrack("", "Opening", "The Plan"), "Opening,The Plan"},
		"mp4 track wins over chpl":   {mp4WithChapterTrack(neroList("Nero"), "Track"), "Track"},
		"mp4 chpl alone":             {mp4WithChapterTrack(neroList("Nero One", "Nero Two")), "Nero One,Nero Two"},
		"m4v chpl":                   {m4bWithChapters("Prologue", "Part One"), "Prologue,Part One"},
		"mkv":                        {mkvWithChapters(matroskaFixture), "Opening,The Heist"},
		"mkv chapters at end":        {mkvChaptersAtEnd(matroskaFixture), "Opening,The Heist"},
		"mkv without chapters":       {mkvWithChapters(""), ""},
		"mp4 without chapters":       {box("ftyp", "isom") + box("moov", box("mvhd", strings.Repeat("\x00", 100))), ""},
		"not a container":            {"not really a video", ""},
		"empty":                      {"", ""},
		"mkv every edition hidden":   {mkvWithChapters(ebml(0x1043A770, ebml(0x45B9, ebmlUint(0x45BD, 1), atom(1, "x")))), ""},
		"utf-16 chapter track title": {mp4WithChapterTrack("", "\xfe\xff\x00H\x00i"), "Hi"},
	} {
		if got := strings.Join(readEmbedded(t, tc.body), ","); got != tc.want {
			t.Errorf("%s: chapters = %q, want %q", name, got, tc.want)
		}
	}
}

func TestReadEmbeddedChapters_Times(t *testing.T) {
	for name, body := range map[string]string{
		"mp4": mp4WithChapterTrack("", "a", "b", "c"),
		"mkv": mkvWithChapters(ebml(0x1043A770, ebml(0x45B9, atom(120, "c"), atom(0, "a"), atom(60, "b")))),
	} {
		chapters, err := playback.ContainerChapters{}.ReadEmbeddedChapters(strings.NewReader(body), int64(len(body)))
		if err != nil || len(chapters) != 3 {
			t.Fatalf("%s: %v, %v", name, chapters, err)
		}
		for i, c := range chapters {
			if c.StartMs != int64(i)*60_000 || c.Title != string(rune('a'+i)) {
				t.Errorf("%s: chapter %d = %+v, want %c at %d", name, i, c, 'a'+i, i*60_000)
			}
		}
	}
}

// TestReadEmbeddedChapters_Truncated cuts each fixture at every length: each
// cut reads as no chapters or fails as ErrInvalidChapters, never panics.
func TestReadEmbeddedChapters_Truncated(t *testing.T) {
	for _, body := range []string{mp4WithChapterTrack(neroList("Nero"), "One", "Two"), mkvChaptersAtEnd(matroskaFixture)} {
		for n := range len(body) {
			cut := body[:n]
			_, err := playback.ContainerChapters{}.ReadEmbeddedChapters(strings.NewReader(cut), int64(len(cut)))
			if err != nil && !errors.Is(err, playback.ErrInvalidChapters) {
				t.Fatalf("cut at %d: %v, want ErrInvalidChapters", n, err)
			}
			// A file that shrank since Stat said how long it was.
			_, err = playback.ContainerChapters{}.ReadEmbeddedChapters(strings.NewReader(cut), int64(len(body)))
			if err != nil && !errors.Is(err, playback.ErrInvalidChapters) {
				t.Fatalf("shrunk to %d: %v, want ErrInvalidChapters", n, err)
			}
		}
	}
}

func TestReadEmbeddedChapters_RefusesHostileFiles(t *testing.T) {
	var atoms []string
	for i := range 1001 {
		atoms = append(atoms, atom(uint64(i), "x"))
	}
	tooMany := ebml(0x45B9, atoms...)
	chapterTrack := mp4WithChapterTrack("", "a")
	for name, body := range map[string]string{
		"box past its parent":      box("ftyp", "isom") + "\x7f\xff\xff\xffmoov",
		"chapter track missing":    strings.Replace(chapterTrack, "chap"+u32(2), "chap"+u32(9), 1),
		"sample past the file":     strings.Replace(chapterTrack, "stco\x00\x00\x00\x00"+u32(1)+u32(28), "stco\x00\x00\x00\x00"+u32(1)+u32(0x7fffffff), 1),
		"too many mkv chapters":    mkvWithChapters(ebml(0x1043A770, tooMany)),
		"mkv chapters over 1 MiB":  mkvWithChapters(ebml(0x1043A770, ebml(0xEC, strings.Repeat("\x00", 1<<20)))),
		"mkv seek past segment":    mkvHeader + ebml(0x18538067, ebml(0x114D9B74, ebml(0x4DBB, ebml(0x53AB, "\x10\x43\xA7\x70"), ebmlUint(0x53AC, 1<<40)))),
		"mkv atom with no start":   mkvWithChapters(ebml(0x1043A770, ebml(0x45B9, ebml(0xB6, ebml(0x80, ebml(0x85, "x")))))),
		"mkv element past segment": mkvHeader + ebml(0x18538067, "\x10\x43\xA7\x70\x01\x7f\xff\xff\xff\xff\xff\xff"),
		"mkv bad element id":       mkvHeader + ebml(0x18538067, "\x00\x00\x00"),
	} {
		chapters, err := playback.ContainerChapters{}.ReadEmbeddedChapters(strings.NewReader(body), int64(len(body)))
		if !errors.Is(err, playback.ErrInvalidChapters) {
			t.Errorf("%s: ReadEmbeddedChapters = %v, %v, want ErrInvalidChapters", name, chapters, err)
		}
	}
}

// hugeFile is a 4 GiB MP4 that exists only as its header and moov: ftyp, a
// 64-bit mdat that runs almost to the end, and moov after it. Every other
// byte reads as zero. read counts the bytes asked for.
type hugeFile struct {
	head, tail string
	size, read int64
}

func newHugeFile(moov string) *hugeFile {
	const size = 4 << 30
	head := box("ftyp", "isom")
	mdat := size - int64(len(head)) - int64(len(moov))
	head += u32(1) + "mdat" + string(binary.BigEndian.AppendUint64(nil, uint64(mdat)))
	return &hugeFile{head: head, tail: moov, size: size}
}

func (f *hugeFile) ReadAt(p []byte, off int64) (int, error) {
	f.read += int64(len(p))
	if off >= f.size {
		return 0, io.EOF
	}
	n := 0
	for ; n < len(p) && off+int64(n) < f.size; n++ {
		at := off + int64(n)
		switch {
		case at < int64(len(f.head)):
			p[n] = f.head[at]
		case at >= f.size-int64(len(f.tail)):
			p[n] = f.tail[at-(f.size-int64(len(f.tail)))]
		default:
			p[n] = 0
		}
	}
	if n < len(p) {
		return n, io.EOF
	}
	return n, nil
}

func TestReadEmbeddedChapters_HugeFileCostsLittle(t *testing.T) {
	f := newHugeFile(box("moov", box("udta", box("chpl", neroList("Only")))))
	chapters, err := playback.ContainerChapters{}.ReadEmbeddedChapters(f, f.size)
	if err != nil || len(chapters) != 1 || chapters[0].Title != "Only" {
		t.Fatalf("ReadEmbeddedChapters = %v, %v", chapters, err)
	}
	if f.read > 1<<10 {
		t.Errorf("read %d bytes of a 4 GiB file, want under 1 KiB", f.read)
	}
}

// FuzzReadEmbeddedChapters feeds the container readers arbitrary bytes: none
// may panic, a failure is ErrInvalidChapters, and whatever comes back is
// bounded and in order.
func FuzzReadEmbeddedChapters(f *testing.F) {
	for _, seed := range []string{
		mp4WithChapterTrack(neroList("Nero"), "One", "Two"),
		m4bWithChapters("A", "B"),
		mkvWithChapters(matroskaFixture),
		mkvChaptersAtEnd(matroskaFixture),
		"", "\x1a\x45\xdf\xa3", "\x00\x00\x00\x08ftyp",
	} {
		f.Add([]byte(seed))
	}
	f.Fuzz(func(t *testing.T, body []byte) {
		r := &countingReader{src: strings.NewReader(string(body))}
		chapters, err := playback.ContainerChapters{}.ReadEmbeddedChapters(r, int64(len(body)))
		if r.read > 4<<20 {
			t.Fatalf("read %d bytes", r.read)
		}
		if err != nil {
			if !errors.Is(err, playback.ErrInvalidChapters) {
				t.Fatalf("ReadEmbeddedChapters = %v, want ErrInvalidChapters on failure", err)
			}
			return
		}
		if len(chapters) > 1000 {
			t.Fatalf("ReadEmbeddedChapters gave %d chapters", len(chapters))
		}
		for i, chapter := range chapters {
			if chapter.StartMs < 0 || len(chapter.Title) > 256 || (i > 0 && chapter.StartMs < chapters[i-1].StartMs) {
				t.Fatalf("ReadEmbeddedChapters[%d] = %+v", i, chapter)
			}
		}
	})
}

// countingReader counts the bytes asked of src.
type countingReader struct {
	src  io.ReaderAt
	read int64
}

func (c *countingReader) ReadAt(p []byte, off int64) (int, error) {
	c.read += int64(len(p))
	return c.src.ReadAt(p, off)
}
