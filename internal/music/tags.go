package music

import (
	"bytes"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"github.com/dhowden/tag"
	"io"
	"math"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

// MaxTagBytes is the most of a file that is ever read as tag data: an ID3v2
// tag, the FLAC metadata blocks, an MP4 ilst atom, an Ogg comment header, a
// WAV LIST chunk or an ASF header object. A file declaring more is refused
// with ErrTagTooLarge before anything is allocated for it.
const MaxTagBytes = 16 << 20

var (
	// ErrUnsupported is returned for a file that is not one of the audio
	// formats this package reads.
	ErrUnsupported = errors.New("audiotagutil: not a supported audio format")
	// ErrTagTooLarge is returned when a tag declares a length above
	// MaxTagBytes, above the file's size or above the structure holding it.
	ErrTagTooLarge = errors.New("audiotagutil: tag declares more data than allowed")
	// ErrMalformed is returned for a tag that cannot be parsed, including one
	// that made the tag library panic.
	ErrMalformed = errors.New("audiotagutil: malformed tag")
	// ErrNoPicture is returned by ReadPicture for a file with no embedded
	// picture.
	ErrNoPicture = errors.New("audiotagutil: no embedded picture")
)

// ReadParams names the file to read.
type ReadParams struct {
	// File is the audio file, read at offsets and never whole. A vfs.File
	// satisfies it.
	File io.ReaderAt
	// Size is the file's size from Stat. No length the file declares may
	// exceed it.
	Size int64
}

// ReadResult is what Read found.
type ReadResult struct {
	// Tags are the file's tags and duration. Fields the file does not carry
	// are zero.
	Tags Tags
}

// Tags is the metadata of one track.
type Tags struct {
	// Title is the track title.
	Title string
	// Artist is the track artist.
	Artist string
	// AlbumArtist is the album artist, empty when the file does not name one.
	AlbumArtist string
	// Album is the album title.
	Album string
	// Genre is the genre, with ID3's numeric genres expanded.
	Genre string
	// TrackNo is the track number, 0 when absent.
	TrackNo int
	// DiscNo is the disc number, 0 when absent.
	DiscNo int
	// Year is the release year, 0 when absent.
	Year int
	// Duration is the playing time, 0 when it could not be read.
	Duration time.Duration
	// DurationExact is false when Duration is an estimate from the bitrate
	// and the file size, or unknown.
	DurationExact bool
	// Picture describes the embedded cover, nil when there is none. The
	// picture's bytes are hashed and dropped; ReadPicture reads them again.
	Picture *PictureRef

	// Classical metadata fields (#2995), populated strictly from embedded file
	// tags with zero cloud lookups. Empty/zero when the file carries none.
	Composers     []string
	ComposerSort  string
	Work          string
	WorkSource    string
	Grouping      string
	MovementName  string
	MovementNo    int
	MovementTotal int
	Conductors    []string
	Ensembles     []string
	Soloists      []ClassicalCredit
	Performers    []ClassicalCredit
	MBWorkID      string
	MBRecordingID string
	CatalogNo     string
}

// PictureRef identifies an embedded picture without holding its bytes.
type PictureRef struct {
	// MIMEType is the picture's media type, such as image/jpeg.
	MIMEType string
	// Size is the picture's length in bytes.
	Size int64
	// SHA256 is the hex sha256 of the picture's bytes, the same for every
	// track that embeds the same picture.
	SHA256 string
}

// Read returns the tags, duration and embedded-cover reference of an audio
// file. The front cover is preferred when a file embeds several pictures. A
// file with no tags is not an error: its Tags carry only what the container
// says, such as the duration.
func Read(params ReadParams) (ReadResult, error) {
	found, err := read(params.File, params.Size)
	if err != nil {
		return ReadResult{}, err
	}
	tags := found.tags
	if found.picture != nil {
		tags.Picture = pictureRef(found.picture)
	}
	return ReadResult{Tags: tags}, nil
}

// ReadPictureParams names the file whose embedded picture to read.
type ReadPictureParams struct {
	// File is the audio file, read at offsets and never whole. A vfs.File
	// satisfies it.
	File io.ReaderAt
	// Size is the file's size from Stat.
	Size int64
}

// ReadPictureResult is an embedded picture.
type ReadPictureResult struct {
	// MIMEType is the picture's media type, such as image/jpeg.
	MIMEType string
	// Data is the picture's bytes, at most MaxTagBytes long.
	Data []byte
}

// ReadPicture returns the embedded picture that Read describes in
// Tags.Picture, going through the same checks. A file without one is
// ErrNoPicture.
func ReadPicture(params ReadPictureParams) (ReadPictureResult, error) {
	found, err := read(params.File, params.Size)
	if err != nil {
		return ReadPictureResult{}, err
	}
	if found.picture == nil {
		return ReadPictureResult{}, ErrNoPicture
	}
	return ReadPictureResult{MIMEType: found.picture.mimeType, Data: found.picture.data}, nil
}

// errBudget is what budgetReader returns once its budget is spent. The tag
// library flattens the errors it wraps, so budgetReader also records that it
// happened.
var errBudget = errors.New("audiotagutil: read budget spent")

// parsed is everything one read of a file found.
type parsed struct {
	tags    Tags
	picture *picture
	lyrics  embeddedLyrics
	gain    Gain
	// chapters is where the tags keep their chapter markers, unparsed so
	// that a library scan does not pay for them.
	chapters chapterSource
}

// picture is an embedded picture before it is reduced to a PictureRef.
type picture struct {
	mimeType string
	data     []byte
}

// mpegHeader is one decoded MPEG audio frame header.
type mpegHeader struct {
	mpeg1           bool
	layer           int
	mono            bool
	bitrate         int // bits per second
	sampleRate      int
	samplesPerFrame int
	frameLen        int
}

// mp4Box is one atom: its type, where it starts, its header length and its
// whole length.
type mp4Box struct {
	name     string
	off, hdr int64
	n        int64
}

// budgetReader is the only view of a file the tag library gets: a section the
// caller has already checked, which seeks freely but stops after MaxTagBytes
// have been read from it. The library's large reads grow a buffer as bytes
// arrive, so the budget bounds them too.
type budgetReader struct {
	r     *io.SectionReader
	left  int64
	spent bool
}

func newBudgetReader(src io.ReaderAt, off, n int64) *budgetReader {
	return &budgetReader{r: io.NewSectionReader(src, off, n), left: MaxTagBytes}
}

func (b *budgetReader) Read(p []byte) (int, error) {
	if b.left <= 0 {
		b.spent = true
		return 0, errBudget
	}
	if int64(len(p)) > b.left {
		p = p[:b.left]
	}
	n, err := b.r.Read(p)
	b.left -= int64(n)
	return n, err
}

func (b *budgetReader) Seek(offset int64, whence int) (int64, error) {
	return b.r.Seek(offset, whence)
}

// fieldReader walks length-prefixed fields inside a structure of a known
// length, refusing any declared length longer than what is left of it. It
// never allocates for a field: a skipped field is a seek when the underlying
// reader can seek, and is discarded through a fixed buffer otherwise.
type fieldReader struct {
	r    io.Reader
	left int64
	buf  [8]byte
}

// take reserves n bytes of what is left, or fails with ErrTagTooLarge.
func (f *fieldReader) take(n int64) error {
	if n < 0 || n > f.left {
		return ErrTagTooLarge
	}
	f.left -= n
	return nil
}

func (f *fieldReader) small(n int) ([]byte, error) {
	if err := f.take(int64(n)); err != nil {
		return nil, err
	}
	if _, err := io.ReadFull(f.r, f.buf[:n]); err != nil {
		return nil, ErrMalformed
	}
	return f.buf[:n], nil
}

func (f *fieldReader) u32(order binary.ByteOrder) (uint32, error) {
	b, err := f.small(4)
	if err != nil {
		return 0, err
	}
	return order.Uint32(b), nil
}

// prefix reads the first n bytes of a field into p, which must hold n.
func (f *fieldReader) prefix(p []byte) error {
	if err := f.take(int64(len(p))); err != nil {
		return err
	}
	if _, err := io.ReadFull(f.r, p); err != nil {
		return ErrMalformed
	}
	return nil
}

func (f *fieldReader) skip(n int64) error {
	if err := f.take(n); err != nil {
		return err
	}
	if s, ok := f.r.(io.Seeker); ok {
		if _, err := s.Seek(n, io.SeekCurrent); err != nil {
			return ErrMalformed
		}
		return nil
	}
	if _, err := io.CopyN(io.Discard, f.r, n); err != nil {
		return ErrMalformed
	}
	return nil
}

// maxTextBytes caps one text field. A title is never this long, and a tag that
// claims otherwise should not put megabytes into every row built from it.
const maxTextBytes = 1024

// maxBoxes caps how many chunks, atoms or blocks one structure may hold
// before it is refused, so a file of empty boxes cannot spin a walk for
// billions of iterations.
const maxBoxes = 4096

// frontCover is the picture type the tag library gives a front cover.
const frontCover = "Cover (front)"

// asfHeaderGUID opens every ASF (wma, wmv) file.
var asfHeaderGUID = []byte{0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C}

// read detects the format from the file's first bytes and hands it to that
// format's reader.
func read(src io.ReaderAt, size int64) (parsed, error) {
	if src == nil || size < 12 {
		return parsed{}, ErrUnsupported
	}
	head := make([]byte, 16)
	if err := readFull(src, 0, head); err != nil {
		head = head[:12]
		if err := readFull(src, 0, head); err != nil {
			return parsed{}, ErrUnsupported
		}
	}
	switch {
	case string(head[0:4]) == "fLaC":
		return readFLAC(src, size)
	case string(head[0:4]) == "OggS":
		return readOgg(src, size)
	case string(head[4:8]) == "ftyp":
		return readMP4(src, size)
	case string(head[0:4]) == "RIFF" && string(head[8:12]) == "WAVE":
		return readWAV(src, size)
	case len(head) == 16 && bytes.Equal(head, asfHeaderGUID):
		return readASF(src, size)
	case string(head[0:3]) == "ID3", head[0] == 0xFF && head[1]&0xE0 == 0xE0:
		return readMPEG(src, size)
	}
	return parsed{}, ErrUnsupported
}

// readFull fills p from src at off, failing on a short read.
func readFull(src io.ReaderAt, off int64, p []byte) error {
	n, err := src.ReadAt(p, off)
	if n == len(p) {
		return nil
	}
	if err == nil || errors.Is(err, io.EOF) {
		return io.ErrUnexpectedEOF
	}
	return err
}

// readRegion reads n bytes at off after checking n against MaxTagBytes and
// the file's size. It is how every in-memory parse here gets its bytes.
func readRegion(src io.ReaderAt, size, off, n int64) ([]byte, error) {
	if n < 0 || n > MaxTagBytes || off < 0 || n > size-off {
		return nil, ErrTagTooLarge
	}
	b := make([]byte, n)
	if err := readFull(src, off, b); err != nil {
		return nil, ErrMalformed
	}
	return b, nil
}

// libraryTags runs one of the tag library's readers over a section of the
// file this package has already checked. A panic or an error in the library
// costs this file only.
func libraryTags(src io.ReaderAt, off, n int64, readTags func(io.ReadSeeker) (tag.Metadata, error)) (found parsed, err error) {
	br := newBudgetReader(src, off, n)
	defer func() {
		if r := recover(); r != nil {
			found, err = parsed{}, fmt.Errorf("%w: tag reader panicked: %v", ErrMalformed, r)
		}
	}()
	m, err := readTags(br)
	switch {
	case br.spent:
		return parsed{}, ErrTagTooLarge
	case errors.Is(err, tag.ErrNoTagsFound), errors.Is(err, tag.ErrNotID3v1):
		return parsed{}, nil
	case err != nil:
		return parsed{}, fmt.Errorf("%w: %v", ErrMalformed, err)
	}
	return parsed{tags: metadataTags(m), picture: libraryPicture(m), lyrics: libraryLyrics(m), gain: libraryGain(m), chapters: id3Chapters(m)}, nil
}

// metadataTags copies the library's metadata into Tags.
func metadataTags(m tag.Metadata) Tags {
	track, _ := m.Track()
	disc, _ := m.Disc()
	if m.Format() == tag.VORBIS {
		// The library parses "3/12" as no track at all.
		raw := m.Raw()
		if track == 0 {
			track = leadingInt(rawString(raw, "tracknumber"))
		}
		if disc == 0 {
			disc = leadingInt(rawString(raw, "discnumber"))
		}
	}
	return Tags{
		Title:       cleanText(m.Title()),
		Artist:      cleanText(m.Artist()),
		AlbumArtist: cleanText(m.AlbumArtist()),
		Album:       cleanText(m.Album()),
		Genre:       cleanText(m.Genre()),
		TrackNo:     clampCount(track),
		DiscNo:      clampCount(disc),
		Year:        clampYear(m.Year()),
	}
}

func rawString(raw map[string]interface{}, key string) string {
	s, _ := raw[key].(string)
	return s
}

// libraryPicture picks the front cover when ID3 frames carry several pictures,
// else the first, else whatever the library offers.
func libraryPicture(m tag.Metadata) *picture {
	raw := m.Raw()
	var first *tag.Picture
	for _, base := range []string{"APIC", "PIC"} {
		for i := -1; ; i++ {
			key := base
			if i >= 0 {
				key = base + "_" + strconv.Itoa(i)
			}
			v, ok := raw[key]
			if !ok {
				break
			}
			p, ok := v.(*tag.Picture)
			if !ok || p == nil || len(p.Data) == 0 {
				continue
			}
			if p.Type == frontCover {
				return newPicture(p.MIMEType, p.Data)
			}
			if first == nil {
				first = p
			}
		}
	}
	if first == nil {
		first = m.Picture()
	}
	if first == nil || len(first.Data) == 0 {
		return nil
	}
	return newPicture(first.MIMEType, first.Data)
}

// newPicture keeps a picture's bytes, sniffing the media type when the tag
// gave none or something other than an image type.
func newPicture(mimeType string, data []byte) *picture {
	mimeType = strings.ToLower(strings.TrimSpace(mimeType))
	if !strings.HasPrefix(mimeType, "image/") {
		mimeType = http.DetectContentType(data)
	}
	return &picture{mimeType: mimeType, data: data}
}

func pictureRef(p *picture) *PictureRef {
	sum := sha256.Sum256(p.data)
	return &PictureRef{MIMEType: p.mimeType, Size: int64(len(p.data)), SHA256: hex.EncodeToString(sum[:])}
}

// mergeTags overlays the non-empty fields of over onto base.
func mergeTags(base, over Tags) Tags {
	pick := func(a, b string) string {
		if b != "" {
			return b
		}
		return a
	}
	pickInt := func(a, b int) int {
		if b != 0 {
			return b
		}
		return a
	}
	base.Title = pick(base.Title, over.Title)
	base.Artist = pick(base.Artist, over.Artist)
	base.AlbumArtist = pick(base.AlbumArtist, over.AlbumArtist)
	base.Album = pick(base.Album, over.Album)
	base.Genre = pick(base.Genre, over.Genre)
	base.TrackNo = pickInt(base.TrackNo, over.TrackNo)
	base.DiscNo = pickInt(base.DiscNo, over.DiscNo)
	base.Year = pickInt(base.Year, over.Year)
	if len(over.Composers) > 0 {
		base.Composers = over.Composers
	}
	base.ComposerSort = pick(base.ComposerSort, over.ComposerSort)
	base.Work = pick(base.Work, over.Work)
	base.WorkSource = pick(base.WorkSource, over.WorkSource)
	base.Grouping = pick(base.Grouping, over.Grouping)
	base.MovementName = pick(base.MovementName, over.MovementName)
	base.MovementNo = pickInt(base.MovementNo, over.MovementNo)
	base.MovementTotal = pickInt(base.MovementTotal, over.MovementTotal)
	if len(over.Conductors) > 0 {
		base.Conductors = over.Conductors
	}
	if len(over.Ensembles) > 0 {
		base.Ensembles = over.Ensembles
	}
	if len(over.Soloists) > 0 {
		base.Soloists = over.Soloists
	}
	if len(over.Performers) > 0 {
		base.Performers = over.Performers
	}
	base.MBWorkID = pick(base.MBWorkID, over.MBWorkID)
	base.MBRecordingID = pick(base.MBRecordingID, over.MBRecordingID)
	base.CatalogNo = pick(base.CatalogNo, over.CatalogNo)
	return base
}

// cleanText makes a tag value safe to store: valid UTF-8, no padding NULs or
// surrounding space, and at most maxTextBytes long.
func cleanText(s string) string {
	if len(s) > 4*maxTextBytes {
		s = s[:4*maxTextBytes]
	}
	s = strings.ToValidUTF8(s, "")
	s = strings.TrimSpace(strings.Trim(s, "\x00"))
	if i := strings.IndexByte(s, 0); i >= 0 {
		s = strings.TrimSpace(s[:i])
	}
	if len(s) > maxTextBytes {
		cut := maxTextBytes
		for cut > 0 && !utf8.RuneStart(s[cut]) {
			cut--
		}
		s = s[:cut]
	}
	return s
}

// latin1OrUTF8 decodes a RIFF INFO string, which has no declared encoding:
// UTF-8 when it is valid UTF-8, Latin-1 otherwise.
func latin1OrUTF8(b []byte) string {
	if len(b) > 4*maxTextBytes {
		b = b[:4*maxTextBytes]
	}
	if utf8.Valid(b) {
		return cleanText(string(b))
	}
	r := make([]rune, len(b))
	for i, c := range b {
		r[i] = rune(c)
	}
	return cleanText(string(r))
}

// leadingInt parses the digits that open s, so "3/12" is 3 and "2004-05-01"
// is 2004. Anything else is 0.
func leadingInt(s string) int {
	s = strings.TrimSpace(s)
	end := 0
	for end < len(s) && end < 9 && s[end] >= '0' && s[end] <= '9' {
		end++
	}
	n, _ := strconv.Atoi(s[:end])
	return n
}

func clampCount(n int) int {
	if n < 0 || n > 9999 {
		return 0
	}
	return n
}

func clampYear(n int) int {
	if n < 1 || n > 9999 {
		return 0
	}
	return n
}

// samplesDuration converts a sample count at a rate into a duration, or
// reports false when either is unusable or the result would overflow.
func samplesDuration(samples, rate uint64) (time.Duration, bool) {
	if samples == 0 || rate == 0 {
		return 0, false
	}
	secs := samples / rate
	if secs > math.MaxInt64/uint64(time.Second)-1 {
		return 0, false
	}
	frac := (samples % rate) * uint64(time.Second) / rate
	return time.Duration(secs)*time.Second + time.Duration(frac), true
}

// estimateDuration is bytes over a byte rate, for formats with no exact count.
func estimateDuration(audioBytes int64, bytesPerSecond float64) (time.Duration, bool) {
	if audioBytes <= 0 || bytesPerSecond <= 0 {
		return 0, false
	}
	secs := float64(audioBytes) / bytesPerSecond
	if secs > float64(math.MaxInt64/int64(time.Second)-1) {
		return 0, false
	}
	return time.Duration(secs * float64(time.Second)), true
}

// metadataBlockPicture is the Vorbis comment key holding a base64 FLAC
// picture block, matched case-insensitively.
const metadataBlockPicture = "metadata_block_picture="

// checkVorbisComment walks a Vorbis comment block of n bytes (vendor string,
// comment count, comments) and refuses any declared length that runs past
// it.
func checkVorbisComment(r io.Reader, n int64) error {
	_, err := checkAndReadVorbisComment(r, n)
	return err
}

// checkPictureBlock walks a FLAC picture block of at most n bytes (type, MIME
// type, description, dimensions, data) and refuses any declared length that
// runs past it.
func checkPictureBlock(r io.Reader, n int64) error {
	f := &fieldReader{r: r, left: n}
	if _, err := f.u32(binary.BigEndian); err != nil {
		return err
	}
	for range 2 { // the MIME type, then the description
		l, err := f.u32(binary.BigEndian)
		if err != nil {
			return err
		}
		if err := f.skip(int64(l)); err != nil {
			return err
		}
	}
	if err := f.skip(16); err != nil {
		return err
	}
	dataLen, err := f.u32(binary.BigEndian)
	if err != nil {
		return err
	}
	return f.skip(int64(dataLen))
}
