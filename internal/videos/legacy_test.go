// cspell:ignore hdrl avih strl strh strf odml dmlh IDIT ICRD vids auds movi wmav FILETIME movi dvsd dvvideo RIFX

package videos

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"os"
	"testing"
	"time"
)

// buildASF builds an ASF header holding a File Properties Object and, when
// withStreams, a video and an audio Stream Properties Object, followed by a
// stub of a Data Object.
func buildASF(created time.Time, playTicks, prerollMs uint64, flags uint32, withStreams bool) []byte {
	le := binary.LittleEndian
	object := func(guid []byte, payload []byte) []byte {
		b := append([]byte{}, guid...)
		b = le.AppendUint64(b, uint64(asfObjectHeaderSize+len(payload)))
		return append(b, payload...)
	}

	props := make([]byte, asfFilePropertiesSize)
	if !created.IsZero() {
		ticks := uint64(created.UnixNano()/100) + fileTimeUnixOffset
		le.PutUint64(props[24:32], ticks)
	}
	le.PutUint64(props[40:48], playTicks)
	le.PutUint64(props[56:64], prerollMs)
	le.PutUint32(props[64:68], flags)
	le.PutUint32(props[76:80], 768_000)
	objects := [][]byte{object(asfFileProperties, props)}

	if withStreams {
		stream := func(kind []byte, typeSpecific []byte) []byte {
			p := append([]byte{}, kind...)
			p = append(p, make([]byte, 16)...) // error correction type
			p = append(p, make([]byte, 8)...)  // time offset
			p = le.AppendUint32(p, uint32(len(typeSpecific)))
			p = le.AppendUint32(p, 0) // error correction data length
			p = le.AppendUint16(p, 1) // flags: stream number 1
			p = le.AppendUint32(p, 0) // reserved
			return object(asfStreamProperties, append(p, typeSpecific...))
		}
		video := le.AppendUint32(nil, 320)
		video = le.AppendUint32(video, 240)
		video = append(video, 2)            // reserved flags
		video = le.AppendUint16(video, 40)  // format data size
		video = le.AppendUint32(video, 40)  // biSize
		video = le.AppendUint32(video, 320) // biWidth
		video = le.AppendUint32(video, 240) // biHeight
		video = le.AppendUint16(video, 1)   // planes
		video = le.AppendUint16(video, 24)  // bit count
		video = append(video, "WMV3"...)    // compression
		video = append(video, make([]byte, 20)...)
		audio := le.AppendUint16(nil, 0x0161) // WMA v2
		audio = append(audio, make([]byte, 16)...)
		objects = append(objects, stream(asfVideoMedia, video), stream(asfAudioMedia, audio))
	}

	var body []byte
	for _, o := range objects {
		body = append(body, o...)
	}
	head := append([]byte{}, asfHeaderObject...)
	head = le.AppendUint64(head, uint64(asfHeaderSize+len(body)))
	head = le.AppendUint32(head, uint32(len(objects)))
	head = append(head, 1, 2)
	file := append(head, body...)
	// A Data Object stub, so the header is not the whole file.
	return append(file, make([]byte, 50)...)
}

func TestReadLegacyHeader_ASF(t *testing.T) {
	recorded := time.Date(2004, time.July, 4, 15, 30, 0, 0, time.UTC)
	// 12.5 s of play plus 3 s of preroll.
	file := buildASF(recorded, 155_000_000, 3000, 0x2, true)

	header, err := ReadLegacyHeader(bytes.NewReader(file), int64(len(file)), "Birthday 2004.WMV")
	if err != nil {
		t.Fatalf("ReadLegacyHeader: %v", err)
	}
	want := LegacyHeader{
		Duration:   12500 * time.Millisecond,
		Width:      320,
		Height:     240,
		VideoCodec: "wmv3",
		AudioCodec: "wmav2",
		Bitrate:    768_000,
		RecordedAt: recorded,
	}
	if header != want {
		t.Fatalf("header = %+v, want %+v", header, want)
	}
}

func TestReadLegacyHeader_ASFBroadcastHasNoDuration(t *testing.T) {
	file := buildASF(time.Time{}, 155_000_000, 3000, 0x1, false)
	header, err := ReadLegacyHeader(bytes.NewReader(file), int64(len(file)), "live.asf")
	if err != nil {
		t.Fatalf("ReadLegacyHeader: %v", err)
	}
	if header.Duration != 0 || !header.RecordedAt.IsZero() {
		t.Fatalf("header = %+v, want no duration and no date", header)
	}
}

func TestReadLegacyHeader_ASFUnbelievableDateIsDropped(t *testing.T) {
	for name, created := range map[string]time.Time{
		"before digital video": time.Date(1601, time.January, 2, 0, 0, 0, 0, time.UTC),
		"years ahead":          time.Now().AddDate(5, 0, 0),
	} {
		t.Run(name, func(t *testing.T) {
			file := buildASF(created, 10_000_000, 0, 0, false)
			header, err := ReadLegacyHeader(bytes.NewReader(file), int64(len(file)), "clip.wmv")
			if err != nil {
				t.Fatalf("ReadLegacyHeader: %v", err)
			}
			if !header.RecordedAt.IsZero() {
				t.Fatalf("RecordedAt = %v, want zero", header.RecordedAt)
			}
			if header.Duration != time.Second {
				t.Fatalf("Duration = %v, want 1s", header.Duration)
			}
		})
	}
}

func TestReadLegacyHeader_ASFMalformed(t *testing.T) {
	le := binary.LittleEndian
	good := buildASF(time.Time{}, 10_000_000, 0, 0, true)
	headerSize := int(le.Uint64(good[16:24]))

	cases := map[string]func(b []byte) []byte{
		"wrong GUID": func(b []byte) []byte { b[0] ^= 0xFF; return b },
		"header larger than the file": func(b []byte) []byte {
			le.PutUint64(b[16:24], uint64(len(b)+1))
			return b
		},
		"header smaller than itself": func(b []byte) []byte {
			le.PutUint64(b[16:24], 10)
			return b
		},
		"object overruns the header": func(b []byte) []byte {
			le.PutUint64(b[asfHeaderSize+16:asfHeaderSize+24], uint64(headerSize))
			return b
		},
		"object smaller than its own header": func(b []byte) []byte {
			le.PutUint64(b[asfHeaderSize+16:asfHeaderSize+24], 3)
			return b
		},
		"file properties cut short": func(b []byte) []byte {
			le.PutUint64(b[asfHeaderSize+16:asfHeaderSize+24], asfObjectHeaderSize+10)
			return b
		},
		"no objects": func(b []byte) []byte { le.PutUint32(b[24:28], 0); return b },
	}
	for name, mutate := range cases {
		t.Run(name, func(t *testing.T) {
			b := mutate(append([]byte{}, good...))
			_, err := ReadLegacyHeader(bytes.NewReader(b), int64(len(b)), "clip.wmv")
			if !errors.Is(err, ErrNotAVideo) {
				t.Fatalf("err = %v, want ErrNotAVideo", err)
			}
		})
	}
}

// aviChunk is a RIFF chunk of id holding payload, padded to an even length.
func aviChunk(id string, payload []byte) []byte {
	b := append([]byte(id), binary.LittleEndian.AppendUint32(nil, uint32(len(payload)))...)
	b = append(b, payload...)
	if len(payload)%2 == 1 {
		b = append(b, 0)
	}
	return b
}

// aviList is a LIST chunk of kind holding chunks.
func aviList(kind string, chunks ...[]byte) []byte {
	payload := []byte(kind)
	for _, c := range chunks {
		payload = append(payload, c...)
	}
	return aviChunk("LIST", payload)
}

// buildAVI builds a DV-style AVI: 720x480 at 30000/1001 fps, frames long,
// with grandFrames in an OpenDML header when nonzero, an IDIT date, and an
// INFO creation date.
func buildAVI(frames, grandFrames uint32, idit, icrd string) []byte {
	le := binary.LittleEndian
	avih := make([]byte, aviMainHeaderSize)
	le.PutUint32(avih[0:4], 33367)
	le.PutUint32(avih[4:8], 3_600_000)
	le.PutUint32(avih[16:20], frames)
	le.PutUint32(avih[32:36], 720)
	le.PutUint32(avih[36:40], 480)

	strh := make([]byte, 56)
	copy(strh[0:4], "vids")
	copy(strh[4:8], "dvsd")
	le.PutUint32(strh[20:24], 1001)
	le.PutUint32(strh[24:28], 30000)
	le.PutUint32(strh[32:36], max(frames, grandFrames))
	strf := make([]byte, 40)
	le.PutUint32(strf[0:4], 40)
	le.PutUint32(strf[4:8], 720)
	le.PutUint32(strf[8:12], 480)
	copy(strf[16:20], "dvsd")

	audioStrh := make([]byte, 56)
	copy(audioStrh[0:4], "auds")
	audioStrf := le.AppendUint16(nil, 0x0001)
	audioStrf = le.AppendUint16(audioStrf, 2)
	audioStrf = le.AppendUint32(audioStrf, 48000)
	audioStrf = le.AppendUint32(audioStrf, 192000)
	audioStrf = le.AppendUint16(audioStrf, 4)
	audioStrf = le.AppendUint16(audioStrf, 16)

	hdrl := [][]byte{
		aviChunk("avih", avih),
		aviList("strl", aviChunk("strh", strh), aviChunk("strf", strf)),
		aviList("strl", aviChunk("strh", audioStrh), aviChunk("strf", audioStrf)),
	}
	if grandFrames != 0 {
		hdrl = append(hdrl, aviList("odml", aviChunk("dmlh", le.AppendUint32(make([]byte, 0, 248), grandFrames))))
	}
	if idit != "" {
		hdrl = append(hdrl, aviChunk("IDIT", []byte(idit)))
	}
	body := []byte("AVI ")
	body = append(body, aviList("hdrl", hdrl...)...)
	body = append(body, aviList("movi", aviChunk("00dc", make([]byte, 1000)))...)
	if icrd != "" {
		body = append(body, aviList("INFO", aviChunk("ICRD", []byte(icrd)))...)
	}
	return aviChunk("RIFF", body)
}

func TestReadLegacyHeader_AVI(t *testing.T) {
	file := buildAVI(300, 0, "SAT JUL 03 10:20:30 2004\n\x00", "2003-01-01")

	header, err := ReadLegacyHeader(bytes.NewReader(file), int64(len(file)), "tape1.AVI")
	if err != nil {
		t.Fatalf("ReadLegacyHeader: %v", err)
	}
	want := LegacyHeader{
		Duration:   10010 * time.Millisecond,
		Width:      720,
		Height:     480,
		VideoCodec: "dvvideo",
		AudioCodec: "pcm_s16le",
		Framerate:  30000.0 / 1001.0,
		Bitrate:    3_600_000 * 8,
		RecordedAt: time.Date(2004, time.July, 3, 10, 20, 30, 0, time.Local).UTC(),
	}
	if header != want {
		t.Fatalf("header = %+v, want %+v", header, want)
	}
}

func TestReadLegacyHeader_AVIDates(t *testing.T) {
	cases := []struct {
		name, idit, icrd string
		want             time.Time
	}{
		{"ctime with a padded day", "Mon Jan  5 08:00:00 2009\n", "", time.Date(2009, time.January, 5, 8, 0, 0, 0, time.Local)},
		{"EXIF style", "2007:12:25 09:15:00\x00", "", time.Date(2007, time.December, 25, 9, 15, 0, 0, time.Local)},
		{"INFO creation date alone", "", "2006-05-14", time.Date(2006, time.May, 14, 0, 0, 0, 0, time.Local)},
		{"unreadable IDIT falls back to INFO", "yesterday", "2006-05-14", time.Date(2006, time.May, 14, 0, 0, 0, 0, time.Local)},
		{"year-only INFO is not a date", "", "2006", time.Time{}},
		{"zeroed date", "", "1900-01-01", time.Time{}},
		{"no date", "", "", time.Time{}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			file := buildAVI(30, 0, tc.idit, tc.icrd)
			header, err := ReadLegacyHeader(bytes.NewReader(file), int64(len(file)), "clip.avi")
			if err != nil {
				t.Fatalf("ReadLegacyHeader: %v", err)
			}
			if !header.RecordedAt.Equal(tc.want) {
				t.Fatalf("RecordedAt = %v, want %v", header.RecordedAt, tc.want)
			}
		})
	}
}

// An OpenDML file over a gigabyte counts only its first RIFF's frames in
// avih; dmlh has the whole length.
func TestReadLegacyHeader_AVIOpenDMLLength(t *testing.T) {
	file := buildAVI(300, 108_000, "", "")
	header, err := ReadLegacyHeader(bytes.NewReader(file), int64(len(file)), "long.avi")
	if err != nil {
		t.Fatalf("ReadLegacyHeader: %v", err)
	}
	if want := 3603600 * time.Millisecond; header.Duration != want {
		t.Fatalf("Duration = %v, want %v", header.Duration, want)
	}
}

// A file cut off in its movi list, as a copy that stopped part way is,
// still has its headers.
func TestReadLegacyHeader_AVICutShort(t *testing.T) {
	file := buildAVI(300, 0, "", "")
	movi := bytes.Index(file, []byte("movi"))
	cut := file[:movi+100]
	header, err := ReadLegacyHeader(bytes.NewReader(cut), int64(len(cut)), "cut.avi")
	if err != nil {
		t.Fatalf("ReadLegacyHeader: %v", err)
	}
	if header.Duration != 10010*time.Millisecond || header.Width != 720 {
		t.Fatalf("header = %+v", header)
	}
}

func TestReadLegacyHeader_AVIMalformed(t *testing.T) {
	cases := map[string][]byte{
		"not RIFF":         append([]byte("RIFX"), buildAVI(30, 0, "", "")[4:]...),
		"a WAV file":       append(append([]byte("RIFF"), 4, 0, 0, 0), "WAVE"...),
		"no headers":       aviChunk("RIFF", append([]byte("AVI "), aviList("movi")...)),
		"shorter than one": []byte("RIFF"),
	}
	for name, file := range cases {
		t.Run(name, func(t *testing.T) {
			_, err := ReadLegacyHeader(bytes.NewReader(file), int64(len(file)), "clip.avi")
			if !errors.Is(err, ErrNotAVideo) {
				t.Fatalf("err = %v, want ErrNotAVideo", err)
			}
		})
	}
}

// A header of nothing but empty chunks stops at legacyMaxRecords rather than
// walking all of them.
func TestReadLegacyHeader_AVIManyChunks(t *testing.T) {
	body := []byte("AVI ")
	for range legacyMaxRecords * 4 {
		body = append(body, aviChunk("JUNK", nil)...)
	}
	file := aviChunk("RIFF", body)
	_, err := ReadLegacyHeader(bytes.NewReader(file), int64(len(file)), "junk.avi")
	if !errors.Is(err, ErrNotAVideo) {
		t.Fatalf("err = %v, want ErrNotAVideo", err)
	}
}

// Every prefix of a valid file either parses or is ErrNotAVideo: no panic,
// no other error.
func TestReadLegacyHeader_EveryPrefix(t *testing.T) {
	files := map[string][]byte{
		"clip.wmv": buildASF(time.Date(2004, time.July, 4, 0, 0, 0, 0, time.UTC), 155_000_000, 3000, 0, true),
		"clip.avi": buildAVI(300, 108_000, "2007:12:25 09:15:00", "2006-05-14"),
	}
	for name, file := range files {
		for n := range len(file) {
			_, err := ReadLegacyHeader(bytes.NewReader(file[:n]), int64(n), name)
			if err != nil && !errors.Is(err, ErrNotAVideo) {
				t.Fatalf("%s cut to %d bytes: err = %v, want nil or ErrNotAVideo", name, n, err)
			}
		}
	}
}

// The AVI fixture the error-mapping tests refuse to convert still has a
// length and a size to list.
func TestProbeHeaders_AVIFixture(t *testing.T) {
	f, err := os.Open(aviFixture)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	stat, err := f.Stat()
	if err != nil {
		t.Fatal(err)
	}
	src := Source{File: f, Size: stat.Size(), Name: "unsupported.avi"}

	if _, err := ProbeSource(context.Background(), src); !errors.Is(err, ErrNotAVideo) {
		t.Fatalf("ProbeSource err = %v, want ErrNotAVideo", err)
	}
	info, err := ProbeHeaders(context.Background(), src)
	if err != nil {
		t.Fatalf("ProbeHeaders: %v", err)
	}
	if info.Duration != 500*time.Millisecond || info.Width != 128 || info.Height != 72 || info.VideoCodec != "mpeg4" || info.Framerate != 24 {
		t.Fatalf("info = %+v, want 0.5s of 128x72 mpeg4 at 24 fps", info)
	}
}

func TestProbeHeaders_OtherContainersGoToSprocket(t *testing.T) {
	f, err := os.Open("testdata/h264-aac.mp4")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	stat, err := f.Stat()
	if err != nil {
		t.Fatal(err)
	}
	src := Source{File: f, Size: stat.Size(), Name: "h264-aac.mp4"}
	want, err := ProbeSource(context.Background(), src)
	if err != nil {
		t.Fatal(err)
	}
	got, err := ProbeHeaders(context.Background(), src)
	if err != nil {
		t.Fatal(err)
	}
	if *got != *want {
		t.Fatalf("ProbeHeaders = %+v, want ProbeSource's %+v", got, want)
	}
}

func TestIsLegacyContainer(t *testing.T) {
	for name, want := range map[string]bool{
		"a.wmv": true, "B.WMV": true, "c.asf": true, "d.Avi": true,
		"e.mp4": false, "f.mpg": false, "g.wma": false, "wmv": false,
	} {
		if got := IsLegacyContainer(name); got != want {
			t.Errorf("IsLegacyContainer(%q) = %v, want %v", name, got, want)
		}
	}
}

// FuzzReadLegacyHeader feeds mutated ASF and AVI headers through
// ReadLegacyHeader. The seeds run as a regular test.
func FuzzReadLegacyHeader(f *testing.F) {
	f.Add(buildASF(time.Date(2004, time.July, 4, 0, 0, 0, 0, time.UTC), 155_000_000, 3000, 0, true), true)
	f.Add(buildAVI(300, 108_000, "SAT JUL 03 10:20:30 2004\n", "2006-05-14"), false)
	f.Fuzz(func(t *testing.T, b []byte, asf bool) {
		name := "clip.avi"
		if asf {
			name = "clip.wmv"
		}
		header, err := ReadLegacyHeader(bytes.NewReader(b), int64(len(b)), name)
		if err != nil {
			if !errors.Is(err, ErrNotAVideo) {
				t.Fatalf("err = %v, want ErrNotAVideo", err)
			}
			return
		}
		if header.Duration < 0 || header.Duration > maxLegacyDuration {
			t.Fatalf("Duration = %v out of range", header.Duration)
		}
	})
}
