package music

// cspell:ignore REPLAYGAIN TXXX LUFS

import (
	"context"
	"math"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/dhowden/tag"
)

// Gain is a track's loudness leveling (#4765): the ReplayGain values its tags
// carry, read from the file alone. The Quark never decodes audio to measure
// loudness, so a file nobody tagged has none. Each field is null when the
// file does not carry it.
type Gain struct {
	// TrackGainDB is the change in decibels that brings this track to the
	// ReplayGain reference loudness, negative when it is louder.
	TrackGainDB *float64 `json:"trackGainDb"`
	// TrackPeak is the track's peak sample, 1.0 being full scale.
	TrackPeak *float64 `json:"trackPeak"`
	// AlbumGainDB is the same change for the album as a whole, so that the
	// album's tracks keep their loudness relative to one another.
	AlbumGainDB *float64 `json:"albumGainDb"`
	// AlbumPeak is the album's peak sample, 1.0 being full scale.
	AlbumPeak *float64 `json:"albumPeak"`
}

// empty reports whether the file carried no leveling at all.
func (g Gain) empty() bool {
	return g.TrackGainDB == nil && g.TrackPeak == nil && g.AlbumGainDB == nil && g.AlbumPeak == nil
}

// Bounds a tag value has to fall in to be believed: no real track needs more
// than this much change, and a peak far above full scale is a broken tag.
const (
	maxGainDB = 60.0
	maxPeak   = 10.0
)

// r128ReferenceOffsetDB converts an R128 gain to a ReplayGain one: R128 gains
// (RFC 7845) aim at -23 LUFS, ReplayGain 2 at -18 LUFS.
const r128ReferenceOffsetDB = 5.0

// libraryGain reads the ReplayGain tags out of the library's raw metadata:
// REPLAYGAIN_* in Vorbis comments, ID3 TXXX frames and MP4 freeform atoms,
// and Opus' R128_TRACK_GAIN and R128_ALBUM_GAIN. A REPLAYGAIN_* gain is
// preferred over an R128 one when a file carries both. Names match in any
// case, as taggers write them in either.
func libraryGain(m tag.Metadata) Gain {
	values := map[string]string{}
	for key, v := range m.Raw() {
		switch v := v.(type) {
		case string:
			values[strings.ToLower(key)] = v
		case *tag.Comm:
			// TXXX in ID3v2.3 and 2.4, TXX in 2.2, numbered when repeated.
			if v != nil && strings.HasPrefix(key, "TXX") {
				values[strings.ToLower(v.Description)] = v.Text
			}
		}
	}
	gain := Gain{
		TrackGainDB: replayGainDB(values["replaygain_track_gain"]),
		TrackPeak:   peak(values["replaygain_track_peak"]),
		AlbumGainDB: replayGainDB(values["replaygain_album_gain"]),
		AlbumPeak:   peak(values["replaygain_album_peak"]),
	}
	if gain.TrackGainDB == nil {
		gain.TrackGainDB = r128GainDB(values["r128_track_gain"])
	}
	if gain.AlbumGainDB == nil {
		gain.AlbumGainDB = r128GainDB(values["r128_album_gain"])
	}
	return gain
}

// replayGainDB reads a ReplayGain gain such as "-6.48 dB".
func replayGainDB(s string) *float64 {
	s = strings.ToLower(strings.TrimSpace(strings.Trim(s, "\x00")))
	s = strings.TrimSpace(strings.TrimSuffix(s, "db"))
	v, err := strconv.ParseFloat(s, 64)
	if err != nil || math.IsNaN(v) || math.Abs(v) > maxGainDB {
		return nil
	}
	return &v
}

// r128GainDB reads an R128 gain, a whole number of 1/256 dB, as the
// equivalent ReplayGain gain.
func r128GainDB(s string) *float64 {
	n, err := strconv.ParseInt(strings.TrimSpace(strings.Trim(s, "\x00")), 10, 32)
	if err != nil || n < math.MinInt16 || n > math.MaxInt16 {
		return nil
	}
	v := float64(n)/256 + r128ReferenceOffsetDB
	return &v
}

// peak reads a ReplayGain peak such as "0.988831".
func peak(s string) *float64 {
	v, err := strconv.ParseFloat(strings.TrimSpace(strings.Trim(s, "\x00")), 64)
	if err != nil || math.IsNaN(v) || v < 0 || v > maxPeak {
		return nil
	}
	return &v
}

// FindGainParams names the track whose leveling to read.
type FindGainParams struct {
	Ctx context.Context
	// FS is the files namespace of the device holding the track.
	FS vfs.VFS
	// RelPath is the track's path within FS.
	RelPath string
}

// FindGain returns the ReplayGain values in a track's tags, nil when it
// carries none or its tags cannot be read. The tags are read the way a
// library scan reads them, at offsets and within MaxTagBytes, never whole.
func FindGain(params FindGainParams) (*Gain, error) {
	relPath := accessutil.Canonical(params.RelPath)
	if !isAudioPath(relPath) {
		return nil, ErrNotAudio
	}
	info, err := params.FS.Stat(params.Ctx, relPath)
	if err != nil {
		return nil, err
	}
	if info.IsDir {
		return nil, ErrNotAudio
	}
	f, err := params.FS.Open(params.Ctx, relPath)
	if err != nil {
		return nil, err
	}
	found, err := read(f, info.Size)
	_ = f.Close()
	if err != nil || found.gain.empty() {
		// Unreadable tags are no leveling, not an error: the track still plays.
		return nil, nil
	}
	return &found.gain, nil
}
