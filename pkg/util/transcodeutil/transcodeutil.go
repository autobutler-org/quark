// cspell:ignore tmcd

// Package transcodeutil evaluates what a stream-copy video conversion will
// drop and what it will keep for a given target format.
//
// The rule table in this package is the single source of truth for what
// sprocket's remux preserves per target container. Callers gather a
// SourceInventory from container inspection (embedded subtitles, chapters,
// timecode tracks, rotation, and metadata) and pass it to Evaluate alongside a
// target format. When container inspection is unavailable for a source format,
// DetectionAvailable is false and Evaluate returns an empty result rather than
// guessing.
package transcodeutil

import (
	"fmt"
	"strings"
)

// ContainerFamily names the container family of a source or target video.
type ContainerFamily string

const (
	// FamilyUnknown marks a container family that could not be identified.
	FamilyUnknown ContainerFamily = ""
	// FamilyISOBMFF covers MP4, MOV, M4V, 3GP, and 3G2.
	FamilyISOBMFF ContainerFamily = "isobmff"
	// FamilyMatroska covers Matroska (MKV) and WebM.
	FamilyMatroska ContainerFamily = "matroska"
	// FamilyMPEGTS covers MPEG transport streams (TS, M2TS).
	FamilyMPEGTS ContainerFamily = "mpegts"
)

// DropKind identifies one category of content that a conversion cannot carry
// into the target format.
type DropKind string

const (
	// DropSubtitles means embedded subtitle tracks are not copied.
	DropSubtitles DropKind = "subtitles"
	// DropChapters means embedded chapter markers are not copied.
	DropChapters DropKind = "chapters"
	// DropTimecode means timecode tracks (such as QuickTime tmcd) are not copied.
	DropTimecode DropKind = "timecode"
	// DropRotation means display-matrix rotation/orientation is not preserved.
	DropRotation DropKind = "rotation"
	// DropMetadata means container-level file details (tags, title, location,
	// cover art, or attachments) are not copied.
	DropMetadata DropKind = "metadata"
	// DropAudioTracks means secondary audio tracks beyond the primary one are
	// not copied.
	DropAudioTracks DropKind = "audio_tracks"
	// DropVideoTracks means secondary video tracks beyond the primary one are
	// not copied.
	DropVideoTracks DropKind = "video_tracks"
)

// KeepKind names one part of the video that survives the conversion.
const (
	KeepVideo    = "video"
	KeepAudio    = "audio"
	KeepRotation = "rotation"
)

// maxDisplayLabels caps how many individual track labels are surfaced on one
// DroppedItem so multi-language files keep the dialog concise.
const maxDisplayLabels = 4

// SubtitleTrack describes one embedded subtitle track detected in the source.
type SubtitleTrack struct {
	Language string
	Label    string
	Codec    string
}

// TrackInfo describes one secondary audio or video track detected in the source.
type TrackInfo struct {
	Language string
	Label    string
}

// SourceInventory summarizes what the source video carries, as detected from
// its container headers.
type SourceInventory struct {
	// Family is the source video's container family.
	Family ContainerFamily
	// DetectionAvailable reports whether container inspection could check the
	// source for tracks, subtitles, chapters, and metadata. When false,
	// Evaluate reports nothing rather than guessing.
	DetectionAvailable bool
	// HasVideo and HasAudio report whether the source carries primary video
	// and audio streams.
	HasVideo bool
	HasAudio bool
	// ExtraVideoTracks and ExtraAudioTracks hold any secondary video or audio
	// tracks beyond the primary stream.
	ExtraVideoTracks []TrackInfo
	ExtraAudioTracks []TrackInfo
	// Subtitles lists embedded subtitle tracks detected in the source.
	Subtitles []SubtitleTrack
	// ChapterCount is the number of embedded chapters detected in the source.
	ChapterCount int
	// TimecodeCount is the number of timecode tracks detected in the source.
	TimecodeCount int
	// Rotation is the source's display rotation in degrees (0, 90, 180, 270).
	Rotation int
	// HasMetadata reports whether the source carries user-visible container
	// metadata (such as title, tags, location, cover art, or attachments).
	HasMetadata bool
}

// FormatRule declares what a stream-copy conversion preserves when writing one
// target format. When sprocket learns to carry additional track kinds or
// metadata into a format, flip the corresponding field here.
type FormatRule struct {
	Format             string
	TargetFamily       ContainerFamily
	PreservesSubtitles bool
	PreservesChapters  bool
	PreservesTimecode  bool
	PreservesRotation  bool
	PreservesMetadata  bool
}

// PreservesExtraTracks reports whether remuxing a source of sourceFamily into
// this target preserves secondary audio and video tracks. ISOBMFF and Matroska
// sources copy every video and audio track; MPEG-TS into ISOBMFF copies only
// the first video and first audio stream.
func (r FormatRule) PreservesExtraTracks(sourceFamily ContainerFamily) bool {
	if sourceFamily == FamilyMPEGTS && r.TargetFamily == FamilyISOBMFF {
		return false
	}
	return true
}

// formatRules is the single rule table for every format sprocket remuxes into.
var formatRules = map[string]FormatRule{
	"mp4": {
		Format:            "mp4",
		TargetFamily:      FamilyISOBMFF,
		PreservesRotation: true,
	},
	"mov": {
		Format:            "mov",
		TargetFamily:      FamilyISOBMFF,
		PreservesRotation: true,
	},
	"m4v": {
		Format:            "m4v",
		TargetFamily:      FamilyISOBMFF,
		PreservesRotation: true,
	},
	"3gp": {
		Format:            "3gp",
		TargetFamily:      FamilyISOBMFF,
		PreservesRotation: true,
	},
	"3g2": {
		Format:            "3g2",
		TargetFamily:      FamilyISOBMFF,
		PreservesRotation: true,
	},
	"mkv": {
		Format:            "mkv",
		TargetFamily:      FamilyMatroska,
		PreservesRotation: false,
	},
	"webm": {
		Format:            "webm",
		TargetFamily:      FamilyMatroska,
		PreservesRotation: false,
	},
	"ts": {
		Format:            "ts",
		TargetFamily:      FamilyMPEGTS,
		PreservesRotation: false,
	},
}

// LookupRule returns the conversion rule for target (case-insensitive, with or
// without a leading dot), or false when target is not in the rule table.
func LookupRule(target string) (FormatRule, bool) {
	key := strings.TrimPrefix(strings.ToLower(strings.TrimSpace(target)), ".")
	rule, ok := formatRules[key]
	return rule, ok
}

// EvaluateParams configures one conversion-loss evaluation.
type EvaluateParams struct {
	Source SourceInventory
	Target string
}

// DroppedItem describes one category of content the conversion will drop.
type DroppedItem struct {
	Kind    DropKind `json:"kind"`
	Count   int      `json:"count,omitempty"`
	Labels  []string `json:"labels,omitempty"`
	Summary string   `json:"summary"`
}

// EvaluateResult describes what a stream-copy conversion will drop and keep.
// Drops, Keeps, Warning, and KeptSummary are empty when detection is
// unavailable, the target is unknown, or nothing is dropped.
type EvaluateResult struct {
	Drops       []DroppedItem
	Keeps       []string
	Warning     string
	KeptSummary string
}

// Evaluate compares params.Source against the rule table entry for
// params.Target and reports every category of content the conversion would
// drop, alongside what the output keeps.
func Evaluate(params EvaluateParams) EvaluateResult {
	src := params.Source
	if !src.DetectionAvailable {
		return EvaluateResult{}
	}
	rule, ok := LookupRule(params.Target)
	if !ok {
		return EvaluateResult{}
	}

	var drops []DroppedItem
	var phrases []string

	if n := len(src.Subtitles); n > 0 && !rule.PreservesSubtitles {
		phrase := "subtitles"
		if n > 1 {
			phrase = fmt.Sprintf("%d subtitle tracks", n)
		}
		drops = append(drops, DroppedItem{
			Kind:    DropSubtitles,
			Count:   n,
			Labels:  collectSubtitleLabels(src.Subtitles),
			Summary: phrase,
		})
		phrases = append(phrases, phrase)
	}

	if n := len(src.ExtraAudioTracks); n > 0 && !rule.PreservesExtraTracks(src.Family) {
		labels := collectTrackLabels(src.ExtraAudioTracks)
		phrase := extraTrackPhrase(n, labels, "audio")
		drops = append(drops, DroppedItem{
			Kind:    DropAudioTracks,
			Count:   n,
			Labels:  labels,
			Summary: phrase,
		})
		phrases = append(phrases, phrase)
	}

	if n := len(src.ExtraVideoTracks); n > 0 && !rule.PreservesExtraTracks(src.Family) {
		labels := collectTrackLabels(src.ExtraVideoTracks)
		phrase := extraTrackPhrase(n, labels, "video")
		drops = append(drops, DroppedItem{
			Kind:    DropVideoTracks,
			Count:   n,
			Labels:  labels,
			Summary: phrase,
		})
		phrases = append(phrases, phrase)
	}

	if src.ChapterCount > 0 && !rule.PreservesChapters {
		summary := "1 chapter"
		if src.ChapterCount > 1 {
			summary = fmt.Sprintf("%d chapters", src.ChapterCount)
		}
		drops = append(drops, DroppedItem{
			Kind:    DropChapters,
			Count:   src.ChapterCount,
			Summary: summary,
		})
		phrases = append(phrases, "chapters")
	}

	if src.TimecodeCount > 0 && !rule.PreservesTimecode {
		phrase := "timecode"
		if src.TimecodeCount > 1 {
			phrase = fmt.Sprintf("%d timecode tracks", src.TimecodeCount)
		}
		drops = append(drops, DroppedItem{
			Kind:    DropTimecode,
			Count:   src.TimecodeCount,
			Summary: phrase,
		})
		phrases = append(phrases, phrase)
	}

	hasRotation := normalizeRotation(src.Rotation) != 0
	if hasRotation && !rule.PreservesRotation {
		drops = append(drops, DroppedItem{
			Kind:    DropRotation,
			Summary: "video rotation",
		})
		phrases = append(phrases, "video rotation")
	}

	if src.HasMetadata && !rule.PreservesMetadata {
		drops = append(drops, DroppedItem{
			Kind:    DropMetadata,
			Summary: "file details",
		})
		phrases = append(phrases, "file details")
	}

	if len(drops) == 0 {
		return EvaluateResult{}
	}

	keeps, keptSummary := buildKept(src, rule, hasRotation)
	return EvaluateResult{
		Drops:       drops,
		Keeps:       keeps,
		Warning:     "This version won't keep the " + joinPlainList(phrases) + ".",
		KeptSummary: keptSummary,
	}
}

func buildKept(src SourceInventory, rule FormatRule, hasRotation bool) ([]string, string) {
	var keeps []string
	var phrases []string
	if src.HasVideo {
		keeps = append(keeps, KeepVideo)
		phrases = append(phrases, "picture")
	}
	if src.HasAudio {
		keeps = append(keeps, KeepAudio)
		phrases = append(phrases, "sound")
	}
	if hasRotation && rule.PreservesRotation {
		keeps = append(keeps, KeepRotation)
		phrases = append(phrases, "rotation")
	}
	if len(phrases) == 0 {
		return keeps, ""
	}
	if len(phrases) == 1 {
		return keeps, "It keeps the " + phrases[0] + " as it is."
	}
	return keeps, "It keeps the " + joinPlainList(phrases) + " as they are."
}

func extraTrackPhrase(count int, labels []string, media string) string {
	if count == 1 && len(labels) == 1 {
		return labels[0] + " " + media
	}
	if count == 1 {
		return "extra " + media + " track"
	}
	return fmt.Sprintf("%d extra %s tracks", count, media)
}

func collectSubtitleLabels(tracks []SubtitleTrack) []string {
	var out []string
	seen := make(map[string]bool, len(tracks))
	for _, t := range tracks {
		name := strings.TrimSpace(t.Label)
		if name == "" {
			name = strings.TrimSpace(t.Language)
		}
		if name == "" || seen[strings.ToLower(name)] {
			continue
		}
		seen[strings.ToLower(name)] = true
		out = append(out, name)
		if len(out) >= maxDisplayLabels {
			break
		}
	}
	return out
}

func collectTrackLabels(tracks []TrackInfo) []string {
	var out []string
	seen := make(map[string]bool, len(tracks))
	for _, t := range tracks {
		name := strings.TrimSpace(t.Label)
		if name == "" {
			name = strings.TrimSpace(t.Language)
		}
		if name == "" || seen[strings.ToLower(name)] {
			continue
		}
		seen[strings.ToLower(name)] = true
		out = append(out, name)
		if len(out) >= maxDisplayLabels {
			break
		}
	}
	return out
}

func normalizeRotation(deg int) int {
	r := ((deg % 360) + 360) % 360
	return r
}

func joinPlainList(items []string) string {
	switch len(items) {
	case 0:
		return ""
	case 1:
		return items[0]
	case 2:
		return items[0] + " and " + items[1]
	default:
		return strings.Join(items[:len(items)-1], ", ") + ", and " + items[len(items)-1]
	}
}
