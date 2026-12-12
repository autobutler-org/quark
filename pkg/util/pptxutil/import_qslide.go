package pptxutil

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"strings"
)

// The .qslide an import writes, field for field what quark_slides'
// QslideCodec.encode writes: the same keys in the same order, the same
// defaults left out, and two-space indentation, so a file read back and saved
// by the editor does not change. TestImportTypesMirrorTheCodec holds these to
// the package's golden fixture.

// outPresentation is a whole .qslide. An import streams it a slide at a time
// (see qslideWriter); the type is the shape the stream adds up to.
type outPresentation struct {
	SchemaVersion int        `json:"schemaVersion"`
	Title         string     `json:"title"`
	Size          outSize    `json:"size"`
	Fonts         []outFont  `json:"fonts,omitempty"`
	Theme         string     `json:"theme,omitempty"`
	Slides        []outSlide `json:"slides"`
}

// outSize is the slide size in slide units.
type outSize struct {
	Width  float64 `json:"width"`
	Height float64 `json:"height"`
}

// outFont is one style of a typeface the deck carries: the font file at
// Source, which the editor registers under Family. Bold and italic are left
// out when false.
type outFont struct {
	Family string `json:"family"`
	Bold   bool   `json:"bold,omitempty"`
	Italic bool   `json:"italic,omitempty"`
	Source string `json:"source"`
}

// outSlide is one slide; Elements is never nil.
type outSlide struct {
	ID         string         `json:"id"`
	Background *outBackground `json:"background,omitempty"`
	Elements   []outElement   `json:"elements"`
	Notes      string         `json:"notes,omitempty"`
	Transition *outTransition `json:"transition,omitempty"`
}

// outTransition is a slide's transition; the direction is left out when left
// and the duration when 500 ms, as the codec leaves its defaults out.
type outTransition struct {
	Kind      string `json:"kind"`
	Direction string `json:"direction,omitempty"`
	Duration  int    `json:"duration,omitempty"`
}

// outBackground is a slide's background color, image, or both.
type outBackground struct {
	Color string `json:"color,omitempty"`
	Image string `json:"image,omitempty"`
}

// outElement is one of outText, outShape, outImage, outLine and outGroup.
type outElement any

// outFrame is an element's box; rotation is left out at 0.
type outFrame struct {
	X        float64 `json:"x"`
	Y        float64 `json:"y"`
	Width    float64 `json:"width"`
	Height   float64 `json:"height"`
	Rotation float64 `json:"rotation,omitempty"`
}

// outText is a text box. Paragraphs is never nil.
type outText struct {
	ID          string         `json:"id"`
	Type        string         `json:"type"`
	Frame       outFrame       `json:"frame"`
	Paragraphs  []outParagraph `json:"paragraphs"`
	Anchor      string         `json:"anchor,omitempty"`
	AutoFit     string         `json:"autoFit,omitempty"`
	Placeholder string         `json:"placeholder,omitempty"`
}

// outParagraph is one paragraph. Runs is never nil.
type outParagraph struct {
	Runs        []outRun `json:"runs"`
	Align       string   `json:"align,omitempty"`
	LineSpacing *float64 `json:"lineSpacing,omitempty"`
	List        string   `json:"list,omitempty"`
}

// outRun is a styled span of text.
type outRun struct {
	Text          string   `json:"text"`
	Bold          bool     `json:"bold,omitempty"`
	Italic        bool     `json:"italic,omitempty"`
	Underline     bool     `json:"underline,omitempty"`
	Strikethrough bool     `json:"strikethrough,omitempty"`
	FontSize      *float64 `json:"fontSize,omitempty"`
	FontFamily    *string  `json:"fontFamily,omitempty"`
	Color         string   `json:"color,omitempty"`
}

// outShape is a preset shape.
type outShape struct {
	ID           string             `json:"id"`
	Type         string             `json:"type"`
	Frame        outFrame           `json:"frame"`
	Kind         string             `json:"kind"`
	Preset       string             `json:"preset,omitempty"`
	Adjust       map[string]float64 `json:"adjust,omitempty"`
	Contours     []shapeContour     `json:"contours,omitempty"`
	Fill         string             `json:"fill,omitempty"`
	Stroke       *outStroke         `json:"stroke,omitempty"`
	CornerRadius *float64           `json:"cornerRadius,omitempty"`
	Opacity      *float64           `json:"opacity,omitempty"`
	Shadow       *outShadow         `json:"shadow,omitempty"`
}

// outShadow is a drop shadow in slide units; the offset and blur are left
// out at 0.
type outShadow struct {
	Color string  `json:"color"`
	X     float64 `json:"x,omitempty"`
	Y     float64 `json:"y,omitempty"`
	Blur  float64 `json:"blur,omitempty"`
}

// outStroke is an outline; dash is left out when solid.
type outStroke struct {
	Color string  `json:"color"`
	Width float64 `json:"width"`
	Dash  string  `json:"dash,omitempty"`
}

// outImage is a picture.
type outImage struct {
	ID      string     `json:"id"`
	Type    string     `json:"type"`
	Frame   outFrame   `json:"frame"`
	Source  string     `json:"source"`
	AltText string     `json:"altText,omitempty"`
	Fit     string     `json:"fit,omitempty"`
	Shadow  *outShadow `json:"shadow,omitempty"`
}

// outLine is a straight line; its stroke is always written.
type outLine struct {
	ID       string    `json:"id"`
	Type     string    `json:"type"`
	Frame    outFrame  `json:"frame"`
	Stroke   outStroke `json:"stroke"`
	Flipped  bool      `json:"flipped,omitempty"`
	StartCap string    `json:"startCap,omitempty"`
	EndCap   string    `json:"endCap,omitempty"`
	Opacity  *float64  `json:"opacity,omitempty"`
}

// outGroup is a group; Children is never nil and in group-local frames.
type outGroup struct {
	ID       string       `json:"id"`
	Type     string       `json:"type"`
	Frame    outFrame     `json:"frame"`
	Children []outElement `json:"children"`
}

// qslideWriter streams a .qslide: the header, then each slide as it is
// converted, then the close. What it writes is byte for byte what encoding
// the whole outPresentation with two-space indentation would be.
type qslideWriter struct {
	w      io.Writer
	slides int
}

// header writes everything ahead of the first slide; fonts are left out
// when there are none.
func (q *qslideWriter) header(title string, size outSize, fonts []outFont) error {
	t, err := marshalIndented(title, "  ")
	if err != nil {
		return err
	}
	s, err := marshalIndented(size, "  ")
	if err != nil {
		return err
	}
	f := ""
	if len(fonts) > 0 {
		list, err := marshalIndented(fonts, "  ")
		if err != nil {
			return err
		}
		f = ",\n  \"fonts\": " + list
	}
	_, err = fmt.Fprintf(q.w, "{\n  \"schemaVersion\": %d,\n  \"title\": %s,\n  \"size\": %s%s,\n  \"slides\": [",
		importSchemaVersion, t, s, f)
	return err
}

// slide writes one slide.
func (q *qslideWriter) slide(slide outSlide) error {
	body, err := marshalIndented(slide, "    ")
	if err != nil {
		return err
	}
	sep := ",\n    "
	if q.slides == 0 {
		sep = "\n    "
	}
	q.slides++
	_, err = io.WriteString(q.w, sep+body)
	return err
}

// close ends the slide list and the document.
func (q *qslideWriter) close() error {
	end := "\n  ]\n}\n"
	if q.slides == 0 {
		end = "]\n}\n"
	}
	_, err := io.WriteString(q.w, end)
	return err
}

// marshalIndented is v as indented JSON whose continuation lines carry prefix.
// HTML is not escaped, as dart:convert does not escape it.
func marshalIndented(v any, prefix string) (string, error) {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	enc.SetIndent(prefix, "  ")
	if err := enc.Encode(v); err != nil {
		return "", err
	}
	return strings.TrimSuffix(b.String(), "\n"), nil
}

// round keeps two decimals of a converted length, so a file reads 100.25
// rather than the long tail an EMU division leaves.
func round(v float64) float64 {
	r := math.Round(v*100) / 100
	if r == 0 {
		// Never -0, which JSON would write as "-0".
		return 0
	}
	return r
}
