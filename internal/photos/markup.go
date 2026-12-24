package photos

// Markup (#4196) draws on a photo: pen and highlighter strokes, arrows,
// rectangles and ellipses, each in a color and a width, the way a person
// circles a detail or points at something before sharing a photo, and text
// boxes (#4641) that label it. It is plain vector drawing, with no shape or
// handwriting recognition of any kind.
//
// The edit is a list of marks drawn in order, which the Flutter editor keeps
// as its undo history. The Quark renders the save from the photo through the
// render pipeline in edit.go, a band of rows at a time, and each band
// rasterizes only the marks that reach it. Marks are in fractions of the
// upright photo and widths in fractions of its long side, so the editor's
// preview and the full-size save put them in the same place.
// docs/architecture/photo-edits.md is the design.

import (
	"context"
	"errors"
	"fmt"
	"image"
	"image/color"
	"io"
	"math"
	"net/http"
	"unicode/utf8"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"golang.org/x/image/vector"
)

// ErrInvalidMarkup is an edit with no marks, or a mark that is out of range
// or not a tool.
var ErrInvalidMarkup error = serverutil.NewHttpError(http.StatusBadRequest, "invalid photo markup")

// MarkupTool is what a mark draws.
type MarkupTool string

const (
	// MarkupPen is an opaque freehand line through the mark's points.
	MarkupPen MarkupTool = "pen"
	// MarkupHighlighter is a freehand line through the mark's points at
	// MarkupHighlighterOpacity, so the photo shows through it. Where it crosses
	// itself it is no darker.
	MarkupHighlighter MarkupTool = "highlighter"
	// MarkupArrow is a straight line from the mark's first point to its
	// second, with a head at the second.
	MarkupArrow MarkupTool = "arrow"
	// MarkupRectangle is the outline of the rectangle with two opposite
	// corners at the mark's two points.
	MarkupRectangle MarkupTool = "rectangle"
	// MarkupEllipse is the outline of the ellipse filling that rectangle.
	MarkupEllipse MarkupTool = "ellipse"
	// MarkupText is the mark's Text, filled in its color, with the top-left
	// of its box at the mark's one point. markup_text.go lays it out.
	MarkupText MarkupTool = "text"
)

// MarkupHighlighterOpacity is how much of a highlighter's color covers the photo.
// The quark_widgets PhotoMarkupPainter uses the same number.
const MarkupHighlighterOpacity = 0.4

// MaxMarkupMarks bounds how many marks one edit holds.
const MaxMarkupMarks = 128

// MaxMarkupPoints bounds how many points one pen or highlighter mark holds.
const MaxMarkupPoints = 2048

// MaxMarkupWidth bounds a mark's line width, as a fraction of the photo's long
// side.
const MaxMarkupWidth = 0.1

// MarkupPoint is a place in a photo as fractions of its upright width and height:
// (0, 0) is the top-left corner and (1, 1) the bottom-right.
type MarkupPoint struct {
	X float64 `json:"x"`
	Y float64 `json:"y"`
}

// MarkupColor is an opaque color, a channel at a time.
type MarkupColor struct {
	R uint8 `json:"r" minimum:"0" maximum:"255"`
	G uint8 `json:"g" minimum:"0" maximum:"255"`
	B uint8 `json:"b" minimum:"0" maximum:"255"`
}

// MarkupMark is one thing a person drew.
type MarkupMark struct {
	Tool MarkupTool `json:"tool" enum:"pen,highlighter,arrow,rectangle,ellipse,text"`
	// Points are the path a pen or a highlighter followed, at least one, or
	// two for an arrow (tail, then head), a rectangle or an ellipse (two
	// opposite corners), or one for text (the top-left of its box).
	Points []MarkupPoint `json:"points"`
	Color  MarkupColor   `json:"color"`
	// Width is the line's width as a fraction of the photo's long side,
	// above 0 and at most MaxMarkupWidth. Text has no line and no width.
	Width float64 `json:"width,omitempty" minimum:"0" maximum:"0.1"`
	// Pressures are, for a pen or a highlighter drawn with a stylus that
	// reports it, how hard it pressed at each point, from 0 to 1: one per
	// point, each scaling Width there. Absent draws every point at Width.
	Pressures []float64 `json:"pressures,omitempty"`
	// Text is what a text mark says, one line per newline, with no wrapping:
	// at most MaxMarkupTextRunes characters on MaxMarkupTextLines lines, each
	// one Go Regular can draw. Only text has it.
	Text string `json:"text,omitempty" maxLength:"2000"`
	// Size is a text mark's font size, its em, as a fraction of the photo's
	// long side: above 0 and at most MaxMarkupTextSize. Only text has it.
	Size float64 `json:"size,omitempty" minimum:"0" maximum:"0.25"`
}

// Markup is one markup edit: its marks, drawn in order, so a later one
// covers the earlier ones.
type Markup struct {
	Marks []MarkupMark `json:"marks"`
}

// Validate reports whether m can be rendered.
func (m Markup) Validate() error {
	if len(m.Marks) == 0 {
		return fmt.Errorf("%w: nothing to draw", ErrInvalidMarkup)
	}
	if len(m.Marks) > MaxMarkupMarks {
		return fmt.Errorf("%w: at most %d marks", ErrInvalidMarkup, MaxMarkupMarks)
	}
	runes := 0
	for i, mark := range m.Marks {
		if err := mark.validate(); err != nil {
			return fmt.Errorf("%w: mark %d: %w", ErrInvalidMarkup, i+1, err)
		}
		runes += utf8.RuneCountInString(mark.Text)
	}
	if runes > MaxMarkupTextRunesPerEdit {
		return fmt.Errorf("%w: at most %d characters of text", ErrInvalidMarkup, MaxMarkupTextRunesPerEdit)
	}
	return nil
}

// RenderMarkupParams renders a markup edit.
type RenderMarkupParams struct {
	// Ctx stops rendering when canceled. Nil never cancels.
	Ctx context.Context
	// Source is the photo. It is read from the start, more than once.
	Source io.ReadSeeker
	// Name is the photo's file name, which names its metadata format.
	Name   string
	Markup Markup
	// Dest receives the rendered photo: a PNG for a PNG, a JPEG for anything
	// else.
	Dest io.Writer
}

// RenderMarkupResult describes a rendered photo.
type RenderMarkupResult struct {
	// Format is "jpeg" or "png".
	Format string
	// Width and Height are the rendered photo's size as stored.
	Width, Height int
}

// RenderMarkup decodes the photo and writes it with the markup drawn on, as
// Encode writes it.
func RenderMarkup(params RenderMarkupParams) (RenderMarkupResult, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return RenderMarkupResult{}, err
		}
	}
	if err := params.Markup.Validate(); err != nil {
		return RenderMarkupResult{}, err
	}
	photo, err := Decode(params.Source, params.Name)
	if err != nil {
		return RenderMarkupResult{}, err
	}
	encoded, err := Encode(EncodeParams{
		Ctx: params.Ctx, LoadedPhoto: photo, Output: prepareMarkup(params.Ctx, photo, params.Markup), Dest: params.Dest,
	})
	if err != nil {
		return RenderMarkupResult{}, err
	}
	return RenderMarkupResult(encoded), nil
}

// SaveMarkupParams renders a markup edit and finishes it.
type SaveMarkupParams struct {
	Ctx context.Context
	FS  vfs.VFS
	// Bus hears about the file written. Nil publishes nothing.
	Bus *eventbus.Bus
	// Queries, when set, updates photo_hashes on replace edits and reverts (#3701).
	Queries db.Querier
	// Serial is the device FS belongs to, empty for the internal drive.
	Serial string
	// Store finishes the edit and keeps the original.
	Store *EditStore
	// Path is the photo's path on FS.
	Path string
	// AsCopy writes the result as a new photo instead of over this one.
	AsCopy bool
	// DestDir is, with AsCopy, the folder the copy goes to. Empty is the
	// photo's own.
	DestDir string
	Markup  Markup
}

// SaveMarkup renders the edit and finishes it through SaveRendered: over the
// photo, keeping its original, or as a copy. It returns the path of the file
// that holds the edit: the photo itself after a save over it, or the new
// copy.
//
// A save over the photo keeps the marks beside its original (#4644), so the
// editor can reopen them. When the photo already carries marks kept that
// way, the edit is rendered from the original rather than over the old
// marks, since the editor started from them and sends them all again; a
// copy is rendered the same way and keeps no marks of its own. Saving no
// marks at all over such a photo reverts it, which is the original with
// nothing drawn on it, byte for byte.
func SaveMarkup(params SaveMarkupParams) (string, error) {
	if params.Ctx != nil {
		if err := params.Ctx.Err(); err != nil {
			return "", err
		}
	}
	kept, err := params.Store.Instructions(InstructionsParams{Ctx: params.Ctx, FS: params.FS, Path: params.Path})
	if err != nil {
		return "", err
	}
	if kept.Instructions == nil || kept.Instructions.Markup == nil {
		kept.Original = ""
	}
	if len(params.Markup.Marks) == 0 && kept.Original != "" && !params.AsCopy {
		if err := params.Store.Revert(RevertParams{
			Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Queries: params.Queries, Serial: params.Serial, Path: params.Path,
		}); err != nil {
			return "", err
		}
		return params.Path, nil
	}
	if err := params.Markup.Validate(); err != nil {
		return "", err
	}
	var instructions *EditInstructions
	if !params.AsCopy {
		instructions = &EditInstructions{Markup: &params.Markup}
	}
	saved, err := SaveRendered(SaveRenderedParams{
		Ctx: params.Ctx, FS: params.FS, Bus: params.Bus, Queries: params.Queries, Serial: params.Serial,
		Store: params.Store, Path: params.Path, Source: kept.Original, AsCopy: params.AsCopy, DestDir: params.DestDir,
		Prepare: func(p *LoadedPhoto) (Output, error) {
			return prepareMarkup(params.Ctx, p, params.Markup), nil
		},
		Instructions: instructions,
	})
	if err != nil {
		return "", err
	}
	return saved.Path, nil
}

// MarkupBaseParams draws the photo a markup edit is drawn over.
type MarkupBaseParams struct {
	Ctx   context.Context
	FS    vfs.VFS
	Store *EditStore
	// Path is the photo's path on FS.
	Path string
	// MaxSide is the preview's long side at most, as for PreviewAdjust.
	MaxSide int
	// Dest receives the preview, an upright JPEG with no metadata.
	Dest io.Writer
}

// MarkupBase writes a preview of what the markup editor draws over: the
// photo's kept original when the photo carries kept marks, so they can be
// changed without the old ones showing through, and the photo itself
// otherwise.
func MarkupBase(params MarkupBaseParams) error {
	kept, err := params.Store.Instructions(InstructionsParams{Ctx: params.Ctx, FS: params.FS, Path: params.Path})
	if err != nil {
		return err
	}
	source := params.Path
	if kept.Instructions != nil && kept.Instructions.Markup != nil {
		source = kept.Original
	}
	f, err := params.FS.Open(params.Ctx, source)
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return ErrNotFound
	}
	if err != nil {
		return err
	}
	defer func() { _ = f.Close() }()
	_, err = PreviewAdjust(PreviewAdjustParams{Source: f, Name: source, MaxSide: params.MaxSide, Dest: params.Dest})
	return err
}

// An arrow's head is two lines from its tip, each markupArrowHeadAngle off the
// shaft and markupArrowHeadScale line widths long, or as long as the shaft when
// that is shorter. The quark_widgets PhotoMarkupPainter uses the same
// numbers.
const (
	markupArrowHeadAngle = 0.5236 // 30°, in radians
	markupArrowHeadScale = 4.0
)

// A round cap, a round join and an ellipse are drawn as polygons whose sides
// are about markupCurveStep pixels long, with at least markupMinCurveSides and at most
// markupMaxCurveSides of them.
const (
	markupCurveStep     = 2.0
	markupMinCurveSides = 8
	markupMaxCurveSides = 256
)

// markupMinRadius is the narrowest half line width drawn, in pixels, so a hairline
// on a small photo still covers a pixel.
const markupMinRadius = 0.5

// markupSubpixel is how finely an outline's points are placed: 1/256 of a pixel,
// the rasterizer's own fixed-point step.
const markupSubpixel = 256

// markupBandRows is the band markup asks the pipeline for. Each band rasterizes the
// marks that reach it, so a taller band spreads that setup over more rows.
// It is also the tile Render rasterizes in: see Render.
const markupBandRows = 64

// markupVec is a point in pixels of the upright photo.
type markupVec struct{ x, y float64 }

// markupPolygon is one closed outline, wound so its signed area is positive, with
// its bounding box in whole pixels. Every outline of a mark winds the same
// way, so where two overlap the rasterizer covers the pixel once.
type markupPolygon struct {
	pts    []markupVec
	bounds image.Rectangle
}

// markupShape is one mark fixed to a photo's size: the outlines that make it up,
// their bounding box, and the premultiplied color they are filled with.
type markupShape struct {
	polys  []markupPolygon
	bounds image.Rectangle
	color  color.RGBA
}

// markupRenderer draws a photo's marks a band at a time.
type markupRenderer struct {
	ctx    context.Context
	photo  *LoadedPhoto
	shapes []markupShape
	raster *vector.Rasterizer
	// scratch holds a tile Render draws from above the band it was asked for.
	scratch []uint8
}

// validate reports whether a mark can be rendered.
func (mark MarkupMark) validate() error {
	switch mark.Tool {
	case MarkupPen, MarkupHighlighter:
		if len(mark.Points) < 1 || len(mark.Points) > MaxMarkupPoints {
			return fmt.Errorf("a %s mark takes 1 to %d points", mark.Tool, MaxMarkupPoints)
		}
	case MarkupArrow, MarkupRectangle, MarkupEllipse:
		if len(mark.Points) != 2 {
			return fmt.Errorf("a %s takes two points", mark.Tool)
		}
	case MarkupText:
		if len(mark.Points) != 1 {
			return errors.New("text takes one point")
		}
		if err := validateMarkupText(mark.Text, mark.Size); err != nil {
			return err
		}
	default:
		return fmt.Errorf("tool must be %s, %s, %s, %s, %s or %s", MarkupPen, MarkupHighlighter, MarkupArrow, MarkupRectangle, MarkupEllipse, MarkupText)
	}
	if mark.Tool != MarkupText && (math.IsNaN(mark.Width) || mark.Width <= 0 || mark.Width > MaxMarkupWidth) {
		return fmt.Errorf("width must be above 0 and at most %v", MaxMarkupWidth)
	}
	if mark.Pressures != nil {
		if mark.Tool != MarkupPen && mark.Tool != MarkupHighlighter {
			return fmt.Errorf("a %s takes no pressures", mark.Tool)
		}
		if len(mark.Pressures) != len(mark.Points) {
			return errors.New("pressures must be one per point")
		}
		for _, p := range mark.Pressures {
			if !markupBetween(p, 0, 1) {
				return errors.New("pressures must be from 0 to 1")
			}
		}
	}
	for _, p := range mark.Points {
		if !markupBetween(p.X, 0, 1) || !markupBetween(p.Y, 0, 1) {
			return errors.New("points must lie inside the photo")
		}
	}
	return nil
}

// between reports whether v is a number from lo to hi.
func markupBetween(v, lo, hi float64) bool {
	return !math.IsNaN(v) && v >= lo && v <= hi
}

// prepare fixes the edit to the photo's size.
func prepareMarkup(ctx context.Context, photo *LoadedPhoto, m Markup) Output {
	w, h := photo.Size()
	mk := &markupRenderer{ctx: ctx, photo: photo, raster: vector.NewRasterizer(1, 1)}
	photoRect := image.Rect(0, 0, w, h)
	for _, mark := range m.Marks {
		if s := newMarkupShape(mark, w, h); !s.bounds.Intersect(photoRect).Empty() {
			mk.shapes = append(mk.shapes, s)
		}
	}
	return Output{Width: w, Height: h, BandRows: markupBandRows, Renderer: mk}
}

// newMarkupShape fixes a mark to a w × h photo: the outlines that cover its line.
func newMarkupShape(mark MarkupMark, w, h int) markupShape {
	pts := make([]markupVec, len(mark.Points))
	for i, p := range mark.Points {
		pts[i] = markupVec{p.X * float64(w), p.Y * float64(h)}
	}
	if mark.Tool == MarkupText {
		s := markupShape{color: markupMarkColor(mark)}
		s.addText(mark.Text, pts[0], mark.Size*float64(max(w, h)))
		return s
	}
	width := mark.Width * float64(max(w, h))
	r := math.Max(width/2, markupMinRadius)
	var path []markupVec
	var radii []float64
	closed := false
	switch mark.Tool {
	case MarkupPen, MarkupHighlighter:
		path = pts
		if mark.Pressures != nil {
			radii = make([]float64, len(pts))
			for i, p := range mark.Pressures {
				radii[i] = math.Max(width*p/2, markupMinRadius)
			}
		}
	case MarkupArrow:
		path = []markupVec{pts[0], pts[1]}
	case MarkupRectangle:
		a, b := pts[0], pts[1]
		path = []markupVec{a, {b.x, a.y}, b, {a.x, b.y}}
		closed = true
	case MarkupEllipse:
		path = markupEllipse(pts[0], pts[1])
		closed = true
	}
	s := markupShape{color: markupMarkColor(mark)}
	s.addStroke(path, r, radii, closed)
	if mark.Tool == MarkupArrow {
		for _, arm := range markupArrowHead(pts[0], pts[1], width) {
			s.addStroke([]markupVec{pts[1], arm}, r, nil, false)
		}
	}
	return s
}

// markupMarkColor is a mark's color, premultiplied by its opacity.
func markupMarkColor(mark MarkupMark) color.RGBA {
	if mark.Tool != MarkupHighlighter {
		return color.RGBA{R: mark.Color.R, G: mark.Color.G, B: mark.Color.B, A: 255}
	}
	scale := func(v uint8) uint8 { return uint8(math.Round(float64(v) * MarkupHighlighterOpacity)) }
	return color.RGBA{R: scale(mark.Color.R), G: scale(mark.Color.G), B: scale(mark.Color.B), A: scale(255)}
}

// markupArrowHead is where the two lines of an arrow's head end, for an arrow from
// tail to tip drawn width pixels wide. An arrow with no length has no head.
func markupArrowHead(tail, tip markupVec, width float64) []markupVec {
	dx, dy := tail.x-tip.x, tail.y-tip.y
	length := math.Hypot(dx, dy)
	if length == 0 {
		return nil
	}
	head := math.Min(markupArrowHeadScale*width, length)
	ux, uy := dx/length*head, dy/length*head
	sin, cos := math.Sincos(markupArrowHeadAngle)
	return []markupVec{
		{tip.x + ux*cos - uy*sin, tip.y + ux*sin + uy*cos},
		{tip.x + ux*cos + uy*sin, tip.y - ux*sin + uy*cos},
	}
}

// ellipse is the outline of the ellipse filling the rectangle with opposite
// corners a and b, as a closed markupPolygon.
func markupEllipse(a, b markupVec) []markupVec {
	cx, cy := (a.x+b.x)/2, (a.y+b.y)/2
	rx, ry := math.Abs(b.x-a.x)/2, math.Abs(b.y-a.y)/2
	n := markupCurveSides(math.Max(rx, ry))
	out := make([]markupVec, n)
	for i := range out {
		sin, cos := math.Sincos(2 * math.Pi * float64(i) / float64(n))
		out[i] = markupVec{cx + rx*cos, cy + ry*sin}
	}
	return out
}

// markupCurveSides is how many sides a markupPolygon standing in for a circle of radius
// r pixels has.
func markupCurveSides(r float64) int {
	return min(max(int(math.Ceil(2*math.Pi*r/markupCurveStep)), markupMinCurveSides), markupMaxCurveSides)
}

// addStroke adds the outlines of a line along path, with round caps and
// joins: a disc at each point and a band along each segment, and one from
// the last point back to the first when closed. The line reaches r pixels
// from path, or radii[i] from point i when radii is not nil (pen pressure,
// #4643). A segment between two radii is the trapezoid touching both discs
// along their outer tangents, and one between equal radii a rectangle.
func (s *markupShape) addStroke(path []markupVec, r float64, radii []float64, closed bool) {
	radius := func(i int) float64 {
		if radii == nil {
			return r
		}
		return radii[i]
	}
	for i, p := range path {
		rp := radius(i)
		n := markupCurveSides(rp)
		disc := make([]markupVec, n)
		for k := range disc {
			sin, cos := math.Sincos(2 * math.Pi * float64(k) / float64(n))
			disc[k] = markupVec{p.x + rp*cos, p.y + rp*sin}
		}
		s.addPolygon(disc, true)
		j := i + 1
		if j == len(path) {
			if !closed || len(path) < 3 {
				continue
			}
			j = 0
		}
		q, rq := path[j], radius(j)
		dx, dy := q.x-p.x, q.y-p.y
		length := math.Hypot(dx, dy)
		if length <= math.Abs(rp-rq) {
			// Nothing, or one disc inside the other, which covers the segment.
			continue
		}
		if rp == rq {
			nx, ny := -dy/length*rp, dx/length*rp
			s.addPolygon([]markupVec{{p.x + nx, p.y + ny}, {q.x + nx, q.y + ny}, {q.x - nx, q.y - ny}, {p.x - nx, p.y - ny}}, true)
			continue
		}
		// The outer tangents touch each disc where its normal n has
		// n·(q-p)/length = (rp-rq)/length.
		ux, uy := dx/length, dy/length
		sin := (rp - rq) / length
		cos := math.Sqrt(1 - sin*sin)
		ax, ay := sin*ux-cos*uy, sin*uy+cos*ux
		bx, by := sin*ux+cos*uy, sin*uy-cos*ux
		s.addPolygon([]markupVec{
			{p.x + ax*rp, p.y + ay*rp}, {q.x + ax*rq, q.y + ay*rq},
			{q.x + bx*rq, q.y + by*rq}, {p.x + bx*rp, p.y + by*rp},
		}, true)
	}
}

// addPolygon adds a closed outline to the markupShape, wound so its signed
// area is positive when orient is true. A glyph's contours keep the font's
// winding instead, so a hole, wound the other way, stays empty. One with no
// area adds nothing. Its points snap to 1/markupSubpixel of a pixel, so
// moving them by a band's whole-pixel origin is exact in the rasterizer's
// float32 and a band draws them as the whole photo would.
func (s *markupShape) addPolygon(pts []markupVec, orient bool) {
	area := 0.0
	minX, minY, maxX, maxY := math.Inf(1), math.Inf(1), math.Inf(-1), math.Inf(-1)
	for i := range pts {
		pts[i] = markupVec{math.Round(pts[i].x*markupSubpixel) / markupSubpixel, math.Round(pts[i].y*markupSubpixel) / markupSubpixel}
	}
	for i, p := range pts {
		q := pts[(i+1)%len(pts)]
		area += p.x*q.y - q.x*p.y
		minX, maxX = math.Min(minX, p.x), math.Max(maxX, p.x)
		minY, maxY = math.Min(minY, p.y), math.Max(maxY, p.y)
	}
	if area == 0 {
		return
	}
	if orient && area < 0 {
		for i, j := 0, len(pts)-1; i < j; i, j = i+1, j-1 {
			pts[i], pts[j] = pts[j], pts[i]
		}
	}
	bounds := image.Rect(int(math.Floor(minX)), int(math.Floor(minY)), int(math.Ceil(maxX)), int(math.Ceil(maxY)))
	s.polys = append(s.polys, markupPolygon{pts: pts, bounds: bounds})
	s.bounds = s.bounds.Union(bounds)
}

// Render fills dst with the photo and draws, in order, each mark that
// reaches it, a tile of markupBandRows rows at a time.
//
// The rasterizer's fixed-point math rounds as it goes and carries that
// rounding from one row into the next, so a tile drawn from a different
// first row can differ by a level. Tiles therefore start at a multiple of
// markupBandRows, and a band that starts inside one draws the rows above it
// as well, so any band draws as the whole photo would. The pipeline's bands
// start on a tile, which draws straight into them.
func (mk *markupRenderer) Render(dst *image.RGBA) {
	for y0 := dst.Rect.Min.Y; y0 < dst.Rect.Max.Y; {
		top := y0 - y0%markupBandRows
		y1 := min(top+markupBandRows, dst.Rect.Max.Y)
		rows := image.Rect(dst.Rect.Min.X, y0, dst.Rect.Max.X, y1)
		if top == y0 {
			mk.renderTile(dst.SubImage(rows).(*image.RGBA))
		} else {
			tile := image.Rect(dst.Rect.Min.X, top, dst.Rect.Max.X, y1)
			n := 4 * tile.Dx() * tile.Dy()
			if cap(mk.scratch) < n {
				mk.scratch = make([]uint8, n)
			}
			scratch := &image.RGBA{Pix: mk.scratch[:n], Stride: 4 * tile.Dx(), Rect: tile}
			mk.renderTile(scratch)
			for y := y0; y < y1; y++ {
				i, j := dst.PixOffset(rows.Min.X, y), scratch.PixOffset(rows.Min.X, y)
				copy(dst.Pix[i:i+4*rows.Dx()], scratch.Pix[j:j+4*rows.Dx()])
			}
		}
		y0 = y1
	}
}

// renderTile fills dst with the photo and draws the marks that reach it. A
// mark's outlines are rasterized together, so a highlighter crossing itself
// is no darker where it does.
func (mk *markupRenderer) renderTile(dst *image.RGBA) {
	for y := dst.Rect.Min.Y; y < dst.Rect.Max.Y; y++ {
		if mk.canceled() {
			return
		}
		for x := dst.Rect.Min.X; x < dst.Rect.Max.X; x++ {
			dst.SetRGBA(x, y, mk.photo.At(x, y))
		}
	}
	origin := dst.Rect.Min
	for _, s := range mk.shapes {
		if mk.canceled() {
			return
		}
		if !s.bounds.Overlaps(dst.Rect) {
			continue
		}
		mk.raster.Reset(dst.Rect.Dx(), dst.Rect.Dy())
		for _, poly := range s.polys {
			if !poly.bounds.Overlaps(dst.Rect) {
				continue
			}
			for i, p := range poly.pts {
				x, y := float32(p.x-float64(origin.X)), float32(p.y-float64(origin.Y))
				if i == 0 {
					mk.raster.MoveTo(x, y)
				} else {
					mk.raster.LineTo(x, y)
				}
			}
			mk.raster.ClosePath()
		}
		mk.raster.Draw(dst, dst.Rect, image.NewUniform(s.color), image.Point{})
	}
}

// canceled reports whether the render's context was canceled.
func (mk *markupRenderer) canceled() bool {
	return mk.ctx != nil && mk.ctx.Err() != nil
}

// cspell:ignore rasterizes rasterizer rasterizer's
