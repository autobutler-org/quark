package usersettingsutil

import (
	"fmt"
	"slices"
)

// Subtitles is how this account's video player shows subtitles (#4710). Each
// field left empty means the account never chose, and the player uses its
// default: subtitles off, medium, white, outlined.
type Subtitles struct {
	// Language is the language of the subtitle track to turn on when a video
	// has one, as the subtitle listing names it ("en", "pt-br"), or
	// SubtitleLanguageUntagged for a track whose file name carries none.
	// Empty means subtitles off.
	Language string `json:"language,omitempty"`
	// Size is one of SubtitleSizes.
	Size string `json:"size,omitempty"`
	// Color is one of SubtitleColors.
	Color string `json:"color,omitempty"`
	// Edge is how the text stands off the picture, one of SubtitleEdges:
	// an outline around the letters or a box behind them.
	Edge string `json:"edge,omitempty"`
}

// SubtitleLanguageUntagged is the Language of a track whose name has no
// language in it.
const SubtitleLanguageUntagged = "und"

// maxSubtitleLanguageBytes is the longest language tag Subtitles accepts:
// the longest BCP 47 tag in common use is far shorter.
const maxSubtitleLanguageBytes = 35

// The values Subtitles accepts besides Language.
var (
	SubtitleSizes  = []string{"small", "medium", "large"}
	SubtitleColors = []string{"white", "yellow"}
	SubtitleEdges  = []string{"outline", "box"}
)

// validate refuses a value the player has no rendering for, and a language
// that is not lowercase letters, digits and hyphens. Nil is valid.
func (s *Subtitles) validate() error {
	if s == nil {
		return nil
	}
	if len(s.Language) > maxSubtitleLanguageBytes {
		return fmt.Errorf("subtitle language is longer than %d bytes", maxSubtitleLanguageBytes)
	}
	for _, r := range s.Language {
		if (r < 'a' || r > 'z') && (r < '0' || r > '9') && r != '-' {
			return fmt.Errorf("subtitle language %q is not a lowercase language tag", s.Language)
		}
	}
	for _, field := range []struct {
		name, value string
		allowed     []string
	}{
		{"size", s.Size, SubtitleSizes},
		{"color", s.Color, SubtitleColors},
		{"edge", s.Edge, SubtitleEdges},
	} {
		if field.value != "" && !slices.Contains(field.allowed, field.value) {
			return fmt.Errorf("unknown subtitle %s %q", field.name, field.value)
		}
	}
	return nil
}
