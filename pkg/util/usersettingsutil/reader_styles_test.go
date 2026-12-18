package usersettingsutil_test

import (
	"context"
	"errors"
	"fmt"
	"math"
	"reflect"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/pkg/util/usersettingsutil"
)

func sampleReaderStyle(id, name string) usersettingsutil.ReaderStyle {
	return usersettingsutil.ReaderStyle{
		ID:             id,
		Name:           name,
		Font:           "newsreader",
		TextSize:       20,
		Weight:         400,
		LineHeight:     1.6,
		SideMargin:     24,
		ParagraphStyle: "gap",
		TextAlign:      "left",
		LetterSpacing:  0,
		WordSpacing:    0,
		PageColor:      "sepia",
	}
}

func boolPtr(v bool) *bool { return &v }

// TestReaderStyles_RoundTrip checks saving and loading styles (match-the-app,
// preset palette, custom palette with dimPictures), and that clearing them
// omits the field from the stored JSON.
func TestReaderStyles_RoundTrip(t *testing.T) {
	queries := dbtest.NewDB(t).Queries
	id := addUser(t, queries, "reader")

	styles := []usersettingsutil.ReaderStyle{
		{
			ID:             "style-day",
			Name:           "Daytime",
			Font:           "literata",
			TextSize:       22,
			Weight:         500,
			LineHeight:     1.8,
			SideMargin:     36,
			ParagraphStyle: "indent",
			TextAlign:      "justify",
			LetterSpacing:  0.5,
			WordSpacing:    1.5,
			PageColor:      "",
		},
		{
			ID:             "style_night_1",
			Name:           "Warm Night",
			Font:           "atkinsonHyperlegible",
			TextSize:       27,
			Weight:         700,
			LineHeight:     2.0,
			SideMargin:     16,
			ParagraphStyle: "gap",
			TextAlign:      "left",
			LetterSpacing:  1.2,
			WordSpacing:    3.5,
			PageColor:      "custom",
			CustomPage:     "#000000",
			CustomText:     "#d6b98c",
			DimPictures:    boolPtr(false),
		},
	}

	save(t, queries, id, usersettingsutil.Settings{ReaderStyles: styles})
	if got := load(t, queries, id); !reflect.DeepEqual(got.ReaderStyles, styles) {
		t.Fatalf("Load.ReaderStyles = %+v; want %+v", got.ReaderStyles, styles)
	}

	save(t, queries, id, usersettingsutil.Settings{})
	if got := load(t, queries, id); len(got.ReaderStyles) != 0 {
		t.Errorf("Load after clearing = %+v; want empty", got.ReaderStyles)
	}
	if row, _ := stored(t, queries, id); strings.Contains(row, "readerStyles") {
		t.Errorf("stored settings carry an empty readerStyles: %s", row)
	}
}

// TestReaderStyles_ValidateAllSteps checks every allowed value in every step
// table and enum is accepted, as are 0 styles and exactly MaxReaderStyles.
func TestReaderStyles_ValidateAllSteps(t *testing.T) {
	if err := (usersettingsutil.Settings{}).Validate(); err != nil {
		t.Fatalf("zero styles failed: %v", err)
	}
	if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{}}).Validate(); err != nil {
		t.Fatalf("empty slice failed: %v", err)
	}

	twenty := make([]usersettingsutil.ReaderStyle, usersettingsutil.MaxReaderStyles)
	for i := range twenty {
		twenty[i] = sampleReaderStyle(fmt.Sprintf("style-%02d", i), fmt.Sprintf("Style %d", i))
	}
	if err := (usersettingsutil.Settings{ReaderStyles: twenty}).Validate(); err != nil {
		t.Fatalf("%d styles failed: %v", usersettingsutil.MaxReaderStyles, err)
	}

	for _, font := range usersettingsutil.ReaderStyleFonts {
		s := sampleReaderStyle("f", "Font")
		s.Font = font
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("font %q rejected: %v", font, err)
		}
	}
	for _, size := range usersettingsutil.ReaderStyleTextSizes {
		s := sampleReaderStyle("s", "Size")
		s.TextSize = size
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("textSize %v rejected: %v", size, err)
		}
	}
	for _, weight := range usersettingsutil.ReaderStyleWeights {
		s := sampleReaderStyle("w", "Weight")
		s.Weight = weight
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("weight %d rejected: %v", weight, err)
		}
	}
	for _, lh := range usersettingsutil.ReaderStyleLineHeights {
		s := sampleReaderStyle("lh", "LineHeight")
		s.LineHeight = lh
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("lineHeight %v rejected: %v", lh, err)
		}
	}
	for _, m := range usersettingsutil.ReaderStyleSideMargins {
		s := sampleReaderStyle("m", "Margin")
		s.SideMargin = m
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("sideMargin %v rejected: %v", m, err)
		}
	}
	for _, ps := range usersettingsutil.ReaderStyleParagraphStyles {
		s := sampleReaderStyle("ps", "Para")
		s.ParagraphStyle = ps
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("paragraphStyle %q rejected: %v", ps, err)
		}
	}
	for _, ta := range usersettingsutil.ReaderStyleTextAligns {
		s := sampleReaderStyle("ta", "Align")
		s.TextAlign = ta
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("textAlign %q rejected: %v", ta, err)
		}
	}
	for _, ls := range usersettingsutil.ReaderStyleLetterSpacings {
		s := sampleReaderStyle("ls", "Letter")
		s.LetterSpacing = ls
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("letterSpacing %v rejected: %v", ls, err)
		}
	}
	for _, ws := range usersettingsutil.ReaderStyleWordSpacings {
		s := sampleReaderStyle("ws", "Word")
		s.WordSpacing = ws
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("wordSpacing %v rejected: %v", ws, err)
		}
	}
	for _, pc := range usersettingsutil.ReaderStylePageColors {
		s := sampleReaderStyle("pc", "Page")
		s.PageColor = pc
		if pc == usersettingsutil.ReaderStylePageColorCustom {
			s.CustomPage = "#fff8e7"
			s.CustomText = "#333333"
		}
		if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{s}}).Validate(); err != nil {
			t.Errorf("pageColor %q rejected: %v", pc, err)
		}
	}
	// Exact boundary lengths for id and name.
	boundary := sampleReaderStyle(strings.Repeat("a", usersettingsutil.MaxReaderStyleIDBytes), strings.Repeat("b", usersettingsutil.MaxReaderStyleNameBytes))
	if err := (usersettingsutil.Settings{ReaderStyles: []usersettingsutil.ReaderStyle{boundary}}).Validate(); err != nil {
		t.Errorf("max-length id and name rejected: %v", err)
	}
}

// TestReaderStyles_ValidateRejectsInvalid checks every validation boundary.
func TestReaderStyles_ValidateRejectsInvalid(t *testing.T) {
	tooMany := make([]usersettingsutil.ReaderStyle, usersettingsutil.MaxReaderStyles+1)
	for i := range tooMany {
		tooMany[i] = sampleReaderStyle(fmt.Sprintf("s-%d", i), fmt.Sprintf("Style %d", i))
	}

	mutate := func(fn func(*usersettingsutil.ReaderStyle)) []usersettingsutil.ReaderStyle {
		s := sampleReaderStyle("valid-id", "My style")
		fn(&s)
		return []usersettingsutil.ReaderStyle{s}
	}

	cases := []struct {
		name   string
		styles []usersettingsutil.ReaderStyle
	}{
		{"21 styles", tooMany},
		{"empty id", mutate(func(s *usersettingsutil.ReaderStyle) { s.ID = "" })},
		{"id too long", mutate(func(s *usersettingsutil.ReaderStyle) {
			s.ID = strings.Repeat("x", usersettingsutil.MaxReaderStyleIDBytes+1)
		})},
		{"id with space", mutate(func(s *usersettingsutil.ReaderStyle) { s.ID = "bad id" })},
		{"id with slash", mutate(func(s *usersettingsutil.ReaderStyle) { s.ID = "bad/id" })},
		{"duplicate id", []usersettingsutil.ReaderStyle{
			sampleReaderStyle("same", "First"),
			sampleReaderStyle("same", "Second"),
		}},
		{"empty name", mutate(func(s *usersettingsutil.ReaderStyle) { s.Name = "" })},
		{"whitespace-only name", mutate(func(s *usersettingsutil.ReaderStyle) { s.Name = "   \t " })},
		{"name too long", mutate(func(s *usersettingsutil.ReaderStyle) {
			s.Name = strings.Repeat("a", usersettingsutil.MaxReaderStyleNameBytes+1)
		})},
		{"name invalid utf8", mutate(func(s *usersettingsutil.ReaderStyle) { s.Name = string([]byte{0xff, 0xfe}) })},
		{"name with control char", mutate(func(s *usersettingsutil.ReaderStyle) { s.Name = "Line\nBreak" })},
		{"duplicate name", []usersettingsutil.ReaderStyle{
			sampleReaderStyle("a", "Bedtime"),
			sampleReaderStyle("b", "Bedtime"),
		}},
		{"duplicate name case-insensitive", []usersettingsutil.ReaderStyle{
			sampleReaderStyle("a", "Bedtime"),
			sampleReaderStyle("b", "  bedtime  "),
		}},
		{"unknown font", mutate(func(s *usersettingsutil.ReaderStyle) { s.Font = "comicSans" })},
		{"empty font", mutate(func(s *usersettingsutil.ReaderStyle) { s.Font = "" })},
		{"off-step textSize", mutate(func(s *usersettingsutil.ReaderStyle) { s.TextSize = 15 })},
		{"zero textSize", mutate(func(s *usersettingsutil.ReaderStyle) { s.TextSize = 0 })},
		{"NaN textSize", mutate(func(s *usersettingsutil.ReaderStyle) { s.TextSize = math.NaN() })},
		{"off-step weight", mutate(func(s *usersettingsutil.ReaderStyle) { s.Weight = 300 })},
		{"off-step lineHeight", mutate(func(s *usersettingsutil.ReaderStyle) { s.LineHeight = 1.5 })},
		{"off-step sideMargin", mutate(func(s *usersettingsutil.ReaderStyle) { s.SideMargin = 12 })},
		{"unknown paragraphStyle", mutate(func(s *usersettingsutil.ReaderStyle) { s.ParagraphStyle = "both" })},
		{"unknown textAlign", mutate(func(s *usersettingsutil.ReaderStyle) { s.TextAlign = "center" })},
		{"off-step letterSpacing", mutate(func(s *usersettingsutil.ReaderStyle) { s.LetterSpacing = 0.25 })},
		{"off-step wordSpacing", mutate(func(s *usersettingsutil.ReaderStyle) { s.WordSpacing = 2.0 })},
		{"unknown pageColor", mutate(func(s *usersettingsutil.ReaderStyle) { s.PageColor = "green" })},
		{"custom missing page color", mutate(func(s *usersettingsutil.ReaderStyle) {
			s.PageColor = "custom"
			s.CustomPage = ""
			s.CustomText = "#333333"
		})},
		{"custom missing text color", mutate(func(s *usersettingsutil.ReaderStyle) {
			s.PageColor = "custom"
			s.CustomPage = "#ffffff"
			s.CustomText = ""
		})},
		{"custom uppercase hex", mutate(func(s *usersettingsutil.ReaderStyle) {
			s.PageColor = "custom"
			s.CustomPage = "#FFFFFF"
			s.CustomText = "#000000"
		})},
		{"custom short hex", mutate(func(s *usersettingsutil.ReaderStyle) {
			s.PageColor = "custom"
			s.CustomPage = "#fff"
			s.CustomText = "#000000"
		})},
		{"non-custom bad customPage", mutate(func(s *usersettingsutil.ReaderStyle) {
			s.PageColor = "sepia"
			s.CustomPage = "not-a-color"
		})},
		{"non-custom bad customText", mutate(func(s *usersettingsutil.ReaderStyle) {
			s.PageColor = "sepia"
			s.CustomText = "#12345g"
		})},
	}

	queries := dbtest.NewDB(t).Queries
	userID := addUser(t, queries, "u")

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			s := usersettingsutil.Settings{ReaderStyles: tc.styles}
			if err := s.Validate(); !errors.Is(err, usersettingsutil.ErrInvalid) {
				t.Errorf("Validate() = %v; want ErrInvalid", err)
			}
			if _, err := usersettingsutil.Save(context.Background(), usersettingsutil.SaveParams{
				Queries: queries, UserID: userID, Settings: s,
			}); !errors.Is(err, usersettingsutil.ErrInvalid) {
				t.Errorf("Save() = %v; want ErrInvalid", err)
			}
		})
	}
}

// TestDecode_ReaderStyles checks JSON decoding enforces strict fields and
// runs style validation.
func TestDecode_ReaderStyles(t *testing.T) {
	validBody := `{"readerStyles":[{"id":"night-1","name":"Bedtime","font":"atkinsonHyperlegible","textSize":24,"weight":500,"lineHeight":1.8,"sideMargin":24,"paragraphStyle":"gap","textAlign":"left","letterSpacing":0,"wordSpacing":0,"pageColor":"custom","customPage":"#000000","customText":"#d6b98c","dimPictures":true}]}`
	got, err := usersettingsutil.Decode(strings.NewReader(validBody))
	if err != nil {
		t.Fatalf("Decode valid = %v", err)
	}
	if len(got.ReaderStyles) != 1 || got.ReaderStyles[0].ID != "night-1" || got.ReaderStyles[0].CustomText != "#d6b98c" {
		t.Fatalf("Decode valid got %+v", got.ReaderStyles)
	}

	unknownField := `{"readerStyles":[{"id":"a","name":"A","font":"newsreader","textSize":20,"weight":400,"lineHeight":1.6,"sideMargin":24,"paragraphStyle":"gap","textAlign":"left","letterSpacing":0,"wordSpacing":0,"extra":1}]}`
	if _, err := usersettingsutil.Decode(strings.NewReader(unknownField)); !errors.Is(err, usersettingsutil.ErrInvalid) {
		t.Errorf("Decode unknown field = %v; want ErrInvalid", err)
	}
}
