package videos

// cspell:words elst mdhd hdlr vide soun moof mvex trak mdia edts

import (
	"bytes"
	"context"
	"encoding/binary"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// The playback matrix (#3418) lists, for each kind of clip a trim or a remux
// writes, how it hides its lead-in and what each of Quark's players does with
// that: docs/architecture/video-playback-matrix.md. Playback itself is checked
// by hand on the devices. These tests pin the file half of every row, so a
// manual pass only has to answer what the player shows: the clip reports the
// start a player that honors the hiding shows it from, lasts from there to
// the end it was asked for, and holds its audio within one AAC frame of its
// video, the bound sprocket keeps without re-encoding (#2378).

// sparseMKVFixture is the Matroska twin of sparseGOPFixture, from sprocket's
// corpus: keyframes at 0 and 3 seconds only.
const sparseMKVFixture = "testdata/h264-gop72.mkv"

// The cut every trim row makes: between the sparse fixtures' two keyframes,
// so the only keyframe to copy from is the one at zero and the lead-in is
// 1.8 seconds, long enough that a player showing it is plain to see.
const (
	matrixStart = 1800 * time.Millisecond
	matrixEnd   = 3500 * time.Millisecond
	matrixFPS   = 24
)

// mp4Track is what the matrix reads from one MP4 track: its handler, its
// timescale and duration from mdhd, and its edit list's entries.
type mp4Track struct {
	handler   string
	timescale uint32
	duration  uint64
	edits     []mp4Edit
}

// mp4Edit is one elst entry, in the movie and media timescales respectively.
type mp4Edit struct {
	segment   uint64
	mediaTime int64
}

// at is a time on the track's timescale as a Duration.
func (tr mp4Track) at(units int64) time.Duration {
	return time.Duration(units) * time.Second / time.Duration(tr.timescale)
}

// skipped is how much of the track its edit list hides from the front.
func (tr mp4Track) skipped() time.Duration {
	if len(tr.edits) == 0 {
		return 0
	}
	return tr.at(tr.edits[0].mediaTime)
}

// presented is how long the track plays: its media less the hidden lead-in.
func (tr mp4Track) presented() time.Duration {
	return tr.at(int64(tr.duration)) - tr.skipped()
}

// aacFrame is one AAC frame, 1024 samples, on an audio track whose
// timescale is its sample rate, as an AAC track's is.
func (tr mp4Track) aacFrame() time.Duration {
	return tr.at(1024)
}

// child is the payload of the first box of type typ in data, a run of boxes.
func child(data []byte, typ string) []byte {
	for len(data) >= 8 {
		size := int(binary.BigEndian.Uint32(data))
		if size < 8 || size > len(data) {
			return nil
		}
		if string(data[4:8]) == typ {
			return data[8:size]
		}
		data = data[size:]
	}
	return nil
}

// children is the payload of every box of type typ in data.
func children(data []byte, typ string) [][]byte {
	var out [][]byte
	for len(data) >= 8 {
		size := int(binary.BigEndian.Uint32(data))
		if size < 8 || size > len(data) {
			break
		}
		if string(data[4:8]) == typ {
			out = append(out, data[8:size])
		}
		data = data[size:]
	}
	return out
}

// mp4Tracks reads every track of the MP4 in data. The files are a few dozen
// kilobytes, so they are read whole; the boxes walked are the ones every
// writer sprocket has puts where ISO/IEC 14496-12 says.
func mp4Tracks(t *testing.T, data []byte) (tracks []mp4Track, fragmented bool) {
	t.Helper()
	moov := child(data, "moov")
	if moov == nil {
		t.Fatal("no moov box")
	}
	for _, trak := range children(moov, "trak") {
		mdia := child(trak, "mdia")
		hdlr, mdhd := child(mdia, "hdlr"), child(mdia, "mdhd")
		if len(hdlr) < 12 || len(mdhd) < 24 {
			t.Fatal("a track has no hdlr or mdhd")
		}
		tr := mp4Track{handler: string(hdlr[8:12])}
		if mdhd[0] == 1 {
			tr.timescale = binary.BigEndian.Uint32(mdhd[20:])
			tr.duration = binary.BigEndian.Uint64(mdhd[24:])
		} else {
			tr.timescale = binary.BigEndian.Uint32(mdhd[12:])
			tr.duration = uint64(binary.BigEndian.Uint32(mdhd[16:]))
		}
		if elst := child(child(trak, "edts"), "elst"); len(elst) >= 8 {
			v1 := elst[0] == 1
			p := elst[8:]
			for range binary.BigEndian.Uint32(elst[4:]) {
				if v1 {
					tr.edits = append(tr.edits, mp4Edit{binary.BigEndian.Uint64(p), int64(binary.BigEndian.Uint64(p[8:]))})
					p = p[20:]
				} else {
					tr.edits = append(tr.edits, mp4Edit{uint64(binary.BigEndian.Uint32(p)), int64(int32(binary.BigEndian.Uint32(p[4:])))})
					p = p[12:]
				}
			}
		}
		tracks = append(tracks, tr)
	}
	return tracks, child(moov, "mvex") != nil && bytes.Contains(data, []byte("moof"))
}

// trackOf is the track with handler h.
func trackOf(t *testing.T, tracks []mp4Track, h string) mp4Track {
	t.Helper()
	for _, tr := range tracks {
		if tr.handler == h {
			return tr
		}
	}
	t.Fatalf("no %s track in %+v", h, tracks)
	return mp4Track{}
}

// trimInto trims the fixture at src into a host file named as, which picks
// the output's container, and returns the result and the clip's path.
func trimInto(t *testing.T, src, as string) (TrimResult, string) {
	t.Helper()
	source := openFixture(t, src)
	source.Name = as
	out := filepath.Join(t.TempDir(), as)
	result, err := Trim(context.Background(), TrimParams{Source: source, Output: create(t, out), Start: matrixStart, End: matrixEnd})
	if err != nil {
		t.Fatal(err)
	}
	return result, out
}

// probedDuration is how long the clip at p says it lasts.
func probedDuration(t *testing.T, p string) time.Duration {
	t.Helper()
	info, err := Probe(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	return info.Duration
}

// TestPlaybackMatrixMP4TrimHidesItsLeadIn is the matrix's mp4→mp4 row: the
// lead-in back to the keyframe at zero is hidden by one edit per track, so a
// player that honors edit lists shows the clip from the start asked for, and
// actualStartMs says so. Both tracks play for the same time within one AAC
// frame, and both end at the end asked for, so they start together too.
func TestPlaybackMatrixMP4TrimHidesItsLeadIn(t *testing.T) {
	result, out := trimInto(t, sparseGOPFixture, "clip.mp4")
	if result.Start != matrixStart {
		t.Fatalf("Start = %v, want the %v asked for", result.Start, matrixStart)
	}
	data, err := os.ReadFile(out)
	if err != nil {
		t.Fatal(err)
	}
	tracks, fragmented := mp4Tracks(t, data)
	if fragmented {
		t.Fatal("an MP4 cut of an MP4 is fragmented; the matrix expects a plain one")
	}
	video, audio := trackOf(t, tracks, "vide"), trackOf(t, tracks, "soun")
	for _, tr := range []mp4Track{video, audio} {
		if len(tr.edits) != 1 {
			t.Fatalf("the %s track's edit list is %+v, want one entry hiding its lead-in", tr.handler, tr.edits)
		}
	}
	if !within(video.skipped(), matrixStart, matrixFPS) {
		t.Errorf("the video hides %v, want the %v lead-in back to the keyframe at zero", video.skipped(), matrixStart)
	}
	if audio.skipped() < 0 || audio.skipped() > audio.aacFrame() {
		t.Errorf("the audio hides %v, want part of the one %v frame straddling the start", audio.skipped(), audio.aacFrame())
	}
	if d := video.presented() - audio.presented(); d > audio.aacFrame() || d < -audio.aacFrame() {
		t.Errorf("video plays %v and audio %v, %v apart, want at most one %v AAC frame", video.presented(), audio.presented(), d, audio.aacFrame())
	}
	if got := probedDuration(t, out); !within(got, matrixEnd-matrixStart, matrixFPS) {
		t.Errorf("clip lasts %v, want %v give or take a frame", got, matrixEnd-matrixStart)
	}
}

// TestPlaybackMatrixMKVTrimHidesItsLeadIn is the mkv row: Matroska hides the
// lead-in with CodecDelay rather than an edit list, so actualStartMs is the
// start asked for and the clip lasts from there. A player that reads
// CodecDelay only for Opus shows the lead-in from the keyframe instead; that
// is what the manual pass records.
func TestPlaybackMatrixMKVTrimHidesItsLeadIn(t *testing.T) {
	result, out := trimInto(t, sparseMKVFixture, "clip.mkv")
	if result.Start != matrixStart {
		t.Fatalf("Start = %v, want the %v asked for", result.Start, matrixStart)
	}
	if got := probedDuration(t, out); !within(got, matrixEnd-matrixStart, matrixFPS) {
		t.Errorf("clip lasts %v, want %v give or take a frame", got, matrixEnd-matrixStart)
	}
}

// TestPlaybackMatrixTSTrimShowsItsLeadIn is the .ts row: a transport stream
// cannot hide a frame, so the clip plays from the keyframe, and
// actualStartMs says the keyframe rather than the start asked for, so the
// label matches what every player shows. The clip lasts at least from the
// keyframe to the end, which a hidden lead-in would not. A TS clip probes up
// to two frames past its end, whether trimmed or remuxed (#5058), so the
// upper bound waits on that.
func TestPlaybackMatrixTSTrimShowsItsLeadIn(t *testing.T) {
	result, out := trimInto(t, sparseGOPFixture, "clip.ts")
	if result.Start != 0 {
		t.Fatalf("Start = %v, want the keyframe at zero, since a TS shows its lead-in", result.Start)
	}
	if got, want := probedDuration(t, out), matrixEnd-frames(1, matrixFPS); got < want {
		t.Errorf("clip lasts %v, want at least %v: the lead-in from the keyframe is shown", got, want)
	}
}

// TestPlaybackMatrixMKVRemuxIntoMP4 is the remux row: a Matroska source goes
// into MP4 as a fragmented file. Nothing is cut, so the clip keeps the
// source's length, and its tracks begin together within one AAC frame.
func TestPlaybackMatrixMKVRemuxIntoMP4(t *testing.T) {
	out := filepath.Join(t.TempDir(), "clip.mp4")
	if err := Remux(context.Background(), RemuxParams{Source: openFixture(t, sparseMKVFixture), Output: create(t, out), Format: "mp4"}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(out)
	if err != nil {
		t.Fatal(err)
	}
	tracks, fragmented := mp4Tracks(t, data)
	if !fragmented {
		t.Fatal("a Matroska remux into MP4 is not fragmented; the matrix's row for it no longer applies")
	}
	video, audio := trackOf(t, tracks, "vide"), trackOf(t, tracks, "soun")
	if d := video.skipped() - audio.skipped(); d > audio.aacFrame() || d < -audio.aacFrame() {
		t.Errorf("video skips %v and audio %v, %v apart, want at most one %v AAC frame", video.skipped(), audio.skipped(), d, audio.aacFrame())
	}
	want := probedDuration(t, sparseMKVFixture)
	if got := probedDuration(t, out); !within(got, want, matrixFPS) {
		t.Errorf("remux lasts %v, want the source's %v give or take a frame", got, want)
	}
}
