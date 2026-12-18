package transcodeutil_test

import (
	"slices"
	"testing"

	"github.com/autobutler-org/quark/pkg/util/transcodeutil"
)

func TestLookupRuleCoversEveryWritableFormat(t *testing.T) {
	cases := []struct {
		format            string
		wantFamily        transcodeutil.ContainerFamily
		preservesRotation bool
	}{
		{"mp4", transcodeutil.FamilyISOBMFF, true},
		{"MOV", transcodeutil.FamilyISOBMFF, true},
		{".m4v", transcodeutil.FamilyISOBMFF, true},
		{"3gp", transcodeutil.FamilyISOBMFF, true},
		{"3g2", transcodeutil.FamilyISOBMFF, true},
		{"mkv", transcodeutil.FamilyMatroska, false},
		{"webm", transcodeutil.FamilyMatroska, false},
		{"ts", transcodeutil.FamilyMPEGTS, false},
	}
	for _, tc := range cases {
		rule, ok := transcodeutil.LookupRule(tc.format)
		if !ok {
			t.Fatalf("LookupRule(%q) = not found, want rule", tc.format)
		}
		if rule.TargetFamily != tc.wantFamily {
			t.Errorf("LookupRule(%q).TargetFamily = %q, want %q", tc.format, rule.TargetFamily, tc.wantFamily)
		}
		if rule.PreservesRotation != tc.preservesRotation {
			t.Errorf("LookupRule(%q).PreservesRotation = %v, want %v", tc.format, rule.PreservesRotation, tc.preservesRotation)
		}
		if rule.PreservesSubtitles || rule.PreservesChapters || rule.PreservesTimecode || rule.PreservesMetadata {
			t.Errorf("LookupRule(%q) unexpectedly preserves subtitles/chapters/timecode/metadata: %+v", tc.format, rule)
		}
	}
	if _, ok := transcodeutil.LookupRule("avi"); ok {
		t.Error("LookupRule(avi) = found, want false")
	}
}

func TestEvaluateDetectionUnavailableSaysNothing(t *testing.T) {
	got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{
		Source: transcodeutil.SourceInventory{
			Family:             transcodeutil.FamilyMPEGTS,
			DetectionAvailable: false,
			HasVideo:           true,
			HasAudio:           true,
			Subtitles:          []transcodeutil.SubtitleTrack{{Language: "en"}},
			ChapterCount:       3,
			Rotation:           90,
		},
		Target: "mp4",
	})
	if len(got.Drops) != 0 || got.Warning != "" || got.KeptSummary != "" || len(got.Keeps) != 0 {
		t.Fatalf("Evaluate with DetectionAvailable=false = %+v, want empty", got)
	}
}

func TestEvaluateUnknownTargetSaysNothing(t *testing.T) {
	got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{
		Source: transcodeutil.SourceInventory{
			Family:             transcodeutil.FamilyISOBMFF,
			DetectionAvailable: true,
			HasVideo:           true,
			Subtitles:          []transcodeutil.SubtitleTrack{{Language: "en"}},
		},
		Target: "avi",
	})
	if len(got.Drops) != 0 || got.Warning != "" {
		t.Fatalf("Evaluate for unknown target = %+v, want empty", got)
	}
}

func TestEvaluateCleanVideoHasNoWarning(t *testing.T) {
	got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{
		Source: transcodeutil.SourceInventory{
			Family:             transcodeutil.FamilyISOBMFF,
			DetectionAvailable: true,
			HasVideo:           true,
			HasAudio:           true,
		},
		Target: "mkv",
	})
	if len(got.Drops) != 0 || got.Warning != "" || got.KeptSummary != "" {
		t.Fatalf("Evaluate for clean video = %+v, want empty", got)
	}
}

func TestEvaluateSingleSubtitleMatchesPlainWording(t *testing.T) {
	got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{
		Source: transcodeutil.SourceInventory{
			Family:             transcodeutil.FamilyISOBMFF,
			DetectionAvailable: true,
			HasVideo:           true,
			HasAudio:           true,
			Subtitles:          []transcodeutil.SubtitleTrack{{Language: "en", Label: "English"}},
		},
		Target: "mkv",
	})
	if got.Warning != "This version won't keep the subtitles." {
		t.Errorf("Warning = %q, want %q", got.Warning, "This version won't keep the subtitles.")
	}
	if got.KeptSummary != "It keeps the picture and sound as they are." {
		t.Errorf("KeptSummary = %q", got.KeptSummary)
	}
	if !slices.Equal(got.Keeps, []string{transcodeutil.KeepVideo, transcodeutil.KeepAudio}) {
		t.Errorf("Keeps = %v", got.Keeps)
	}
	if len(got.Drops) != 1 || got.Drops[0].Kind != transcodeutil.DropSubtitles || got.Drops[0].Count != 1 {
		t.Fatalf("Drops = %+v", got.Drops)
	}
	if !slices.Equal(got.Drops[0].Labels, []string{"English"}) {
		t.Errorf("Labels = %v, want [English]", got.Drops[0].Labels)
	}
}

func TestEvaluateRotationDiffersByTargetContainer(t *testing.T) {
	rotated := transcodeutil.SourceInventory{
		Family:             transcodeutil.FamilyISOBMFF,
		DetectionAvailable: true,
		HasVideo:           true,
		HasAudio:           true,
		Rotation:           90,
	}

	// MOV -> MP4 keeps display-matrix rotation, so nothing is dropped.
	toMP4 := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: rotated, Target: "mp4"})
	if len(toMP4.Drops) != 0 || toMP4.Warning != "" {
		t.Errorf("rotated MOV -> MP4 = %+v, want no warning", toMP4)
	}

	// MOV -> MKV drops rotation.
	toMKV := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: rotated, Target: "mkv"})
	if toMKV.Warning != "This version won't keep the video rotation." {
		t.Errorf("rotated MOV -> MKV Warning = %q", toMKV.Warning)
	}
	if toMKV.KeptSummary != "It keeps the picture and sound as they are." {
		t.Errorf("rotated MOV -> MKV KeptSummary = %q", toMKV.KeptSummary)
	}

	// MOV -> TS also drops rotation.
	toTS := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: rotated, Target: "ts"})
	if toTS.Warning != "This version won't keep the video rotation." {
		t.Errorf("rotated MOV -> TS Warning = %q", toTS.Warning)
	}

	// Rotated MOV with subtitles -> MP4 drops subtitles but keeps rotation.
	rotatedWithSubs := rotated
	rotatedWithSubs.Subtitles = []transcodeutil.SubtitleTrack{{Language: "en"}}
	subToMP4 := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: rotatedWithSubs, Target: "mp4"})
	if subToMP4.Warning != "This version won't keep the subtitles." {
		t.Errorf("rotated+subs -> MP4 Warning = %q", subToMP4.Warning)
	}
	if subToMP4.KeptSummary != "It keeps the picture, sound, and rotation as they are." {
		t.Errorf("rotated+subs -> MP4 KeptSummary = %q", subToMP4.KeptSummary)
	}
	if !slices.Equal(subToMP4.Keeps, []string{transcodeutil.KeepVideo, transcodeutil.KeepAudio, transcodeutil.KeepRotation}) {
		t.Errorf("Keeps = %v", subToMP4.Keeps)
	}
}

func TestEvaluateMultipleDroppedCategories(t *testing.T) {
	got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{
		Source: transcodeutil.SourceInventory{
			Family:             transcodeutil.FamilyISOBMFF,
			DetectionAvailable: true,
			HasVideo:           true,
			HasAudio:           false,
			Subtitles: []transcodeutil.SubtitleTrack{
				{Language: "en", Label: "English"},
				{Language: "es", Label: "Spanish"},
				{Language: "fr", Label: "French"},
				{Language: "de", Label: "German"},
				{Language: "ja", Label: "Japanese"},
			},
			ChapterCount:  6,
			TimecodeCount: 1,
			Rotation:      270,
			HasMetadata:   true,
		},
		Target: "mkv",
	})
	want := "This version won't keep the 5 subtitle tracks, chapters, timecode, video rotation, and file details."
	if got.Warning != want {
		t.Errorf("Warning = %q, want %q", got.Warning, want)
	}
	if got.KeptSummary != "It keeps the picture as it is." {
		t.Errorf("KeptSummary = %q", got.KeptSummary)
	}
	if len(got.Drops) != 5 {
		t.Fatalf("len(Drops) = %d, want 5: %+v", len(got.Drops), got.Drops)
	}
	// Subtitle labels are capped at 4.
	if len(got.Drops[0].Labels) != 4 {
		t.Errorf("len(Subtitles.Labels) = %d, want 4", len(got.Drops[0].Labels))
	}
}

func TestEvaluateExtraTracksRule(t *testing.T) {
	// ISOBMFF -> MKV preserves secondary audio tracks, so no extra-audio drop.
	isoSource := transcodeutil.SourceInventory{
		Family:             transcodeutil.FamilyISOBMFF,
		DetectionAvailable: true,
		HasVideo:           true,
		HasAudio:           true,
		ExtraAudioTracks:   []transcodeutil.TrackInfo{{Label: "Commentary"}},
	}
	if got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: isoSource, Target: "mkv"}); len(got.Drops) != 0 {
		t.Errorf("ISOBMFF extra audio -> MKV = %+v, want no drops", got)
	}

	// MPEG-TS -> MP4 only keeps the first video and first audio track.
	tsSource := transcodeutil.SourceInventory{
		Family:             transcodeutil.FamilyMPEGTS,
		DetectionAvailable: true,
		HasVideo:           true,
		HasAudio:           true,
		ExtraAudioTracks:   []transcodeutil.TrackInfo{{Label: "Commentary"}},
		ExtraVideoTracks:   []transcodeutil.TrackInfo{{}},
	}
	got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{Source: tsSource, Target: "mp4"})
	want := "This version won't keep the Commentary audio and extra video track."
	if got.Warning != want {
		t.Errorf("TS extra tracks -> MP4 Warning = %q, want %q", got.Warning, want)
	}
}

func TestEvaluateAudioOnlyKeptSummary(t *testing.T) {
	got := transcodeutil.Evaluate(transcodeutil.EvaluateParams{
		Source: transcodeutil.SourceInventory{
			Family:             transcodeutil.FamilyISOBMFF,
			DetectionAvailable: true,
			HasAudio:           true,
			ChapterCount:       2,
		},
		Target: "mkv",
	})
	if got.Warning != "This version won't keep the chapters." {
		t.Errorf("Warning = %q", got.Warning)
	}
	if got.KeptSummary != "It keeps the sound as it is." {
		t.Errorf("KeptSummary = %q", got.KeptSummary)
	}
}
