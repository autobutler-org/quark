package usersettingsutil

import (
	"fmt"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"
)

// ReaderStyle is one saved set of book reader settings (#4863): font, size,
// boldness, spacing, margins, alignment and page color. Saved styles travel
// with the account across devices while each device keeps its own active
// reader settings locally.
type ReaderStyle struct {
	// ID uniquely identifies this style within the account's ReaderStyles.
	ID string `json:"id"`
	// Name is the label the reader gave the style.
	Name string `json:"name"`
	// Font is one of ReaderStyleFonts.
	Font string `json:"font"`
	// TextSize is one of ReaderStyleTextSizes, in logical pixels.
	TextSize float64 `json:"textSize"`
	// Weight is one of ReaderStyleWeights (400, 500, 600 or 700).
	Weight int `json:"weight"`
	// LineHeight is one of ReaderStyleLineHeights.
	LineHeight float64 `json:"lineHeight"`
	// SideMargin is one of ReaderStyleSideMargins, in logical pixels.
	SideMargin float64 `json:"sideMargin"`
	// ParagraphStyle is one of ReaderStyleParagraphStyles ("gap" or "indent").
	ParagraphStyle string `json:"paragraphStyle"`
	// TextAlign is one of ReaderStyleTextAligns ("left" or "justify").
	TextAlign string `json:"textAlign"`
	// LetterSpacing is one of ReaderStyleLetterSpacings, in logical pixels.
	LetterSpacing float64 `json:"letterSpacing"`
	// WordSpacing is one of ReaderStyleWordSpacings, in logical pixels.
	WordSpacing float64 `json:"wordSpacing"`
	// PageColor is one of ReaderStylePageColors, or empty to match the app.
	PageColor string `json:"pageColor,omitempty"`
	// CustomPage is the lowercase #rrggbb page color when PageColor is
	// ReaderStylePageColorCustom.
	CustomPage string `json:"customPage,omitempty"`
	// CustomText is the lowercase #rrggbb text color when PageColor is
	// ReaderStylePageColorCustom.
	CustomText string `json:"customText,omitempty"`
	// DimPictures is whether pictures are dimmed on dark pages. Nil means
	// the reader's default (on).
	DimPictures *bool `json:"dimPictures,omitempty"`
}

// MaxReaderStyles is how many saved reading styles an account can keep.
const MaxReaderStyles = 20

// MaxReaderStyleIDBytes is the longest ReaderStyle.ID accepts.
const MaxReaderStyleIDBytes = 64

// MaxReaderStyleNameBytes is the longest ReaderStyle.Name accepts.
const MaxReaderStyleNameBytes = 100

// ReaderStylePageColorCustom is the PageColor value for a custom page/text pair.
const ReaderStylePageColorCustom = "custom"

// The step tables and enum values ReaderStyle accepts, matching ReaderConfig
// and QuarkReaderPalettes on the client.
var (
	ReaderStyleFonts           = []string{"newsreader", "literata", "atkinsonHyperlegible", "openDyslexic", "geist"}
	ReaderStyleTextSizes       = []float64{14, 16, 18, 20, 22, 24, 27, 30, 34, 38, 43, 48, 54}
	ReaderStyleWeights         = []int{400, 500, 600, 700}
	ReaderStyleLineHeights     = []float64{1.2, 1.4, 1.6, 1.8, 2.0}
	ReaderStyleSideMargins     = []float64{8, 16, 24, 36, 48}
	ReaderStyleParagraphStyles = []string{"gap", "indent"}
	ReaderStyleTextAligns      = []string{"left", "justify"}
	ReaderStyleLetterSpacings  = []float64{0, 0.5, 1.2, 2.4}
	ReaderStyleWordSpacings    = []float64{0, 1.5, 3.5, 6.0}
	ReaderStylePageColors      = []string{"white", "paper", "sepia", "gray", "dark", "black", ReaderStylePageColorCustom}
)

// validateReaderStyles reports more than MaxReaderStyles entries, duplicate
// ids or case-insensitive names, malformed ids or names, or any setting value
// outside its step table.
func validateReaderStyles(styles []ReaderStyle) error {
	if len(styles) > MaxReaderStyles {
		return fmt.Errorf("%d reader styles, at most %d", len(styles), MaxReaderStyles)
	}
	seenIDs := make(map[string]struct{}, len(styles))
	seenNames := make(map[string]struct{}, len(styles))
	for i, s := range styles {
		if err := validateReaderStyleID(s.ID); err != nil {
			return fmt.Errorf("reader style %d: %w", i, err)
		}
		if _, dup := seenIDs[s.ID]; dup {
			return fmt.Errorf("reader style id %q is listed twice", s.ID)
		}
		seenIDs[s.ID] = struct{}{}

		if err := validateReaderStyleName(s.Name); err != nil {
			return fmt.Errorf("reader style %q: %w", s.ID, err)
		}
		key := strings.ToLower(strings.TrimSpace(s.Name))
		if _, dup := seenNames[key]; dup {
			return fmt.Errorf("reader style name %q is listed twice", strings.TrimSpace(s.Name))
		}
		seenNames[key] = struct{}{}

		if err := s.validateValues(); err != nil {
			return fmt.Errorf("reader style %q: %w", s.ID, err)
		}
	}
	return nil
}

func validateReaderStyleID(id string) error {
	if id == "" || len(id) > MaxReaderStyleIDBytes {
		return fmt.Errorf("id length %d is outside 1 through %d bytes", len(id), MaxReaderStyleIDBytes)
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		isLetter := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
		isDigit := c >= '0' && c <= '9'
		if !isLetter && !isDigit && c != '-' && c != '_' {
			return fmt.Errorf("id %q may hold only letters, digits, hyphens and underscores", id)
		}
	}
	return nil
}

func validateReaderStyleName(name string) error {
	if strings.TrimSpace(name) == "" {
		return fmt.Errorf("name is empty")
	}
	if len(name) > MaxReaderStyleNameBytes || !utf8.ValidString(name) {
		return fmt.Errorf("name is longer than %d bytes or not UTF-8", MaxReaderStyleNameBytes)
	}
	for _, r := range name {
		if unicode.IsControl(r) {
			return fmt.Errorf("name holds a control character")
		}
	}
	return nil
}

func (s ReaderStyle) validateValues() error {
	if !slices.Contains(ReaderStyleFonts, s.Font) {
		return fmt.Errorf("unknown font %q", s.Font)
	}
	if !slices.Contains(ReaderStyleTextSizes, s.TextSize) {
		return fmt.Errorf("text size %v is not a valid step", s.TextSize)
	}
	if !slices.Contains(ReaderStyleWeights, s.Weight) {
		return fmt.Errorf("weight %d is not a valid step", s.Weight)
	}
	if !slices.Contains(ReaderStyleLineHeights, s.LineHeight) {
		return fmt.Errorf("line height %v is not a valid step", s.LineHeight)
	}
	if !slices.Contains(ReaderStyleSideMargins, s.SideMargin) {
		return fmt.Errorf("side margin %v is not a valid step", s.SideMargin)
	}
	if !slices.Contains(ReaderStyleParagraphStyles, s.ParagraphStyle) {
		return fmt.Errorf("unknown paragraph style %q", s.ParagraphStyle)
	}
	if !slices.Contains(ReaderStyleTextAligns, s.TextAlign) {
		return fmt.Errorf("unknown text align %q", s.TextAlign)
	}
	if !slices.Contains(ReaderStyleLetterSpacings, s.LetterSpacing) {
		return fmt.Errorf("letter spacing %v is not a valid step", s.LetterSpacing)
	}
	if !slices.Contains(ReaderStyleWordSpacings, s.WordSpacing) {
		return fmt.Errorf("word spacing %v is not a valid step", s.WordSpacing)
	}
	if s.PageColor != "" && !slices.Contains(ReaderStylePageColors, s.PageColor) {
		return fmt.Errorf("unknown page color %q", s.PageColor)
	}
	if s.PageColor == ReaderStylePageColorCustom {
		if !isLowerHexColor(s.CustomPage) {
			return fmt.Errorf("custom page color %q must be #rrggbb", s.CustomPage)
		}
		if !isLowerHexColor(s.CustomText) {
			return fmt.Errorf("custom text color %q must be #rrggbb", s.CustomText)
		}
	} else {
		if s.CustomPage != "" && !isLowerHexColor(s.CustomPage) {
			return fmt.Errorf("custom page color %q must be #rrggbb", s.CustomPage)
		}
		if s.CustomText != "" && !isLowerHexColor(s.CustomText) {
			return fmt.Errorf("custom text color %q must be #rrggbb", s.CustomText)
		}
	}
	return nil
}

func isLowerHexColor(s string) bool {
	if len(s) != 7 || s[0] != '#' {
		return false
	}
	for i := 1; i < 7; i++ {
		c := s[i]
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}
