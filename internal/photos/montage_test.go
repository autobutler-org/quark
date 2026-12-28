package photos

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"errors"
	"image"
	"image/color"
	"image/gif"
	"image/jpeg"
	"io"
	"runtime"
	"runtime/debug"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// montageFS is an internal drive holding files, and its registry.
func montageFS(t *testing.T, files map[string][]byte) (vfs.Registry, vfs.VFS) {
	t.Helper()
	registry := vfs.NewRegistry()
	fsys := vfstest.NewMemVFS(vfs.FilesNamespace(""))
	for p, content := range files {
		if err := fsys.Write(context.Background(), p, bytes.NewReader(content), vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	if err := registry.Register(vfs.Namespace{ID: vfs.FilesNamespace("")}, fsys); err != nil {
		t.Fatal(err)
	}
	return registry, fsys
}

// solidJPEG is a w × h JPEG of one color.
func solidJPEG(t *testing.T, w, h int, c color.RGBA) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for i := 0; i < len(img.Pix); i += 4 {
		img.Pix[i], img.Pix[i+1], img.Pix[i+2], img.Pix[i+3] = c.R, c.G, c.B, 0xff
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 90}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// halvesJPEG is a w × h JPEG whose left half is left and right half right.
func halvesJPEG(t *testing.T, w, h int, left, right color.RGBA) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			c := left
			if x >= w/2 {
				c = right
			}
			img.SetRGBA(x, y, c)
		}
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 95}); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func readImage(t *testing.T, fsys vfs.VFS, p string) image.Image {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	img, _, err := image.Decode(f)
	if err != nil {
		t.Fatal(err)
	}
	return img
}

func readAll(t *testing.T, fsys vfs.VFS, p string) []byte {
	t.Helper()
	f, err := fsys.Open(context.Background(), p)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	b, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

// near reports whether got is within a JPEG's rounding of want.
func near(got color.Color, want color.RGBA) bool {
	r, g, b, _ := got.RGBA()
	d := func(a uint32, b uint8) bool { return int(a>>8)-int(b) < 24 && int(b)-int(a>>8) < 24 }
	return d(r, want.R) && d(g, want.G) && d(b, want.B)
}

var (
	red    = color.RGBA{R: 220, G: 30, B: 30, A: 0xff}
	green  = color.RGBA{R: 30, G: 200, B: 40, A: 0xff}
	blue   = color.RGBA{R: 30, G: 40, B: 220, A: 0xff}
	yellow = color.RGBA{R: 230, G: 220, B: 30, A: 0xff}
	white  = color.RGBA{R: 255, G: 255, B: 255, A: 0xff}
)

// quads is the 2 × 2 layout, top left first, row by row.
var quads = []NormRect{{0, 0, 0.5, 0.5}, {0.5, 0, 0.5, 0.5}, {0, 0.5, 0.5, 0.5}, {0.5, 0.5, 0.5, 0.5}}

// The ticket's acceptance criteria: a four-photo collage from large sources
// saves as one JPEG of the chosen size with every photo where it was put,
// leaves the sources alone, and costs about one source of heap at a time
// rather than all four.
//
// It skips under -race: one goroutine draws the collage, and the tests below
// run the same code with small photos (#5807).
func TestRenderCollage_FourLargeSourcesBoundedMemory(t *testing.T) {
	if raceEnabled {
		t.Skip("draws large photos on one goroutine; the run without -race measures its memory")
	}
	const srcW, srcH = 4000, 3000
	colors := []color.RGBA{red, green, blue, yellow}
	files := map[string][]byte{}
	names := []string{"trip/a.jpg", "trip/b.jpg", "trip/c.jpg", "trip/d.jpg"}
	for i, name := range names {
		files[name] = solidJPEG(t, srcW, srcH, colors[i])
	}
	registry, fsys := montageFS(t, files)
	tiles := make([]CollageTile, 4)
	for i, name := range names {
		tiles[i] = CollageTile{Rect: quads[i], Source: MontageSource{RelPath: name}}
	}

	// Collect garbage promptly, so the samples show what is live rather than
	// when the collector happened to run.
	defer debug.SetGCPercent(debug.SetGCPercent(10))
	runtime.GC()
	var before runtime.MemStats
	runtime.ReadMemStats(&before)
	var peak atomic.Uint64
	stop := make(chan struct{})
	var wg sync.WaitGroup
	wg.Go(func() {
		var m runtime.MemStats
		for {
			select {
			case <-stop:
				return
			case <-time.After(2 * time.Millisecond):
			}
			runtime.ReadMemStats(&m)
			if m.HeapAlloc > peak.Load() {
				peak.Store(m.HeapAlloc)
			}
		}
	})
	result, err := RenderCollage(RenderCollageParams{
		Ctx: context.Background(), Registry: registry, Tiles: tiles,
		Width: 1024, Height: 1024, Border: 16, BorderColor: white,
	})
	close(stop)
	wg.Wait()
	if err != nil {
		t.Fatal(err)
	}

	// One 4000 × 3000 JPEG decodes to 18 MB of 4:2:0 YCbCr; holding all four
	// would be 72 MB. The next source is decoded in one allocation before the
	// collector can take back the last, so two can be on the heap for a
	// moment; three sources' worth leaves room for that and the canvas.
	oneSource := uint64(srcW * srcH * 3 / 2)
	if grew := peak.Load() - min(peak.Load(), before.HeapAlloc); grew > 3*oneSource {
		t.Errorf("heap grew %d MB during the render, over three sources (%d MB)", grew>>20, 3*oneSource>>20)
	}

	if result.RelPath != "trip/a collage.jpg" || len(result.Skipped) != 0 {
		t.Fatalf("result = %+v", result)
	}
	img := readImage(t, fsys, result.RelPath)
	if img.Bounds().Dx() != 1024 || img.Bounds().Dy() != 1024 {
		t.Fatalf("collage is %v, want 1024 × 1024", img.Bounds())
	}
	for i, c := range colors {
		center := collageTileRect(quads[i], 1024, 1024, 16)
		p := center.Min.Add(center.Size().Div(2))
		if !near(img.At(p.X, p.Y), c) {
			t.Errorf("tile %d center = %v, want %v", i, img.At(p.X, p.Y), c)
		}
	}
	if !near(img.At(4, 4), white) || !near(img.At(512, 512), white) {
		t.Errorf("border = %v at the edge, %v in the middle, want white", img.At(4, 4), img.At(512, 512))
	}
	for i, name := range names {
		if !bytes.Equal(readAll(t, fsys, name), files[name]) {
			t.Errorf("source %d changed", i)
		}
	}
}

// rotations is a database that knows one photo's rotation.
type rotations struct {
	db.Querier
	path     string
	quarters int64
}

func (r rotations) GetPhotoRotation(_ context.Context, arg db.GetPhotoRotationParams) (int64, error) {
	if arg.RelPath == r.path {
		return r.quarters, nil
	}
	return 0, sql.ErrNoRows
}

// A tile shows the part of the photo the crop names, in the photo as the
// library shows it: after the user's rotation.
func TestRenderCollage_CropAndRotation(t *testing.T) {
	t.Parallel()
	files := map[string][]byte{
		"halves.jpg": halvesJPEG(t, 200, 100, red, blue),
		"turned.jpg": halvesJPEG(t, 200, 100, red, blue),
	}
	registry, fsys := montageFS(t, files)
	left := NormRect{0, 0, 0.5, 1}
	top := NormRect{0, 0, 1, 0.5}
	result, err := RenderCollage(RenderCollageParams{
		Ctx: context.Background(), Registry: registry,
		// A quarter turn clockwise puts the red left half on top.
		Queries: rotations{path: "turned.jpg", quarters: 1},
		Tiles: []CollageTile{
			{Rect: NormRect{0, 0, 0.5, 1}, Source: MontageSource{RelPath: "halves.jpg"}, Crop: &left},
			{Rect: NormRect{0.5, 0, 0.5, 1}, Source: MontageSource{RelPath: "turned.jpg"}, Crop: &top},
		},
		Width: 200, Height: 100, BorderColor: white,
	})
	if err != nil {
		t.Fatal(err)
	}
	img := readImage(t, fsys, result.RelPath)
	for _, p := range []image.Point{{10, 10}, {90, 90}, {110, 10}, {190, 90}} {
		if !near(img.At(p.X, p.Y), red) {
			t.Errorf("%v = %v, want red", p, img.At(p.X, p.Y))
		}
	}
}

// A photo the Quark cannot decode leaves its tile empty and is named; the
// rest of the collage is still made. A second collage takes a new name.
func TestRenderCollage_SkipsUndecodableAndNumbersNames(t *testing.T) {
	t.Parallel()
	files := map[string][]byte{"a.jpg": solidJPEG(t, 64, 64, red), "b.heic": []byte("not decodable here")}
	registry, fsys := montageFS(t, files)
	params := RenderCollageParams{
		Ctx: context.Background(), Registry: registry,
		Tiles: []CollageTile{
			{Rect: NormRect{0, 0, 0.5, 1}, Source: MontageSource{RelPath: "a.jpg"}},
			{Rect: NormRect{0.5, 0, 0.5, 1}, Source: MontageSource{RelPath: "b.heic"}},
		},
		Width: 128, Height: 64, BorderColor: white,
	}
	result, err := RenderCollage(params)
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Skipped) != 1 || result.Skipped[0].RelPath != "b.heic" {
		t.Errorf("skipped = %v, want b.heic", result.Skipped)
	}
	img := readImage(t, fsys, result.RelPath)
	if !near(img.At(32, 32), red) || !near(img.At(96, 32), white) {
		t.Errorf("tiles = %v, %v, want red then the border color", img.At(32, 32), img.At(96, 32))
	}
	again, err := RenderCollage(params)
	if err != nil {
		t.Fatal(err)
	}
	if again.RelPath != "a collage (1).jpg" {
		t.Errorf("second collage = %q", again.RelPath)
	}

	params.Tiles[0].Source.RelPath = "b.heic"
	if _, err := RenderCollage(params); !errors.Is(err, ErrUndecodable) {
		t.Errorf("nothing decodable: err = %v, want ErrUndecodable", err)
	}
	params.Tiles[0].Source.RelPath = "missing.jpg"
	if _, err := RenderCollage(params); !errors.Is(err, vfs.ErrNotFound) {
		t.Errorf("missing photo: err = %v, want ErrNotFound", err)
	}
}

func TestRenderCollage_RefusesOutOfRange(t *testing.T) {
	registry, _ := montageFS(t, map[string][]byte{"a.jpg": solidJPEG(t, 8, 8, red)})
	tile := CollageTile{Rect: NormRect{0, 0, 1, 1}, Source: MontageSource{RelPath: "a.jpg"}}
	base := RenderCollageParams{Ctx: context.Background(), Registry: registry, Tiles: []CollageTile{tile, tile}, Width: 100, Height: 100}
	for name, mutate := range map[string]func(*RenderCollageParams){
		"one tile":    func(p *RenderCollageParams) { p.Tiles = p.Tiles[:1] },
		"ten tiles":   func(p *RenderCollageParams) { p.Tiles = make([]CollageTile, 10) },
		"too wide":    func(p *RenderCollageParams) { p.Width = MaxCollageSide + 1 },
		"huge border": func(p *RenderCollageParams) { p.Border = 50 },
		"tile outside": func(p *RenderCollageParams) {
			p.Tiles = []CollageTile{tile, {Rect: NormRect{0.5, 0, 1, 1}, Source: tile.Source}}
		},
		"internal dest": func(p *RenderCollageParams) { p.DestDir = ".trash" },
	} {
		params := base
		params.Tiles = append([]CollageTile(nil), base.Tiles...)
		mutate(&params)
		if _, err := RenderCollage(params); !errors.Is(err, ErrInvalidMontage) {
			t.Errorf("%s: err = %v, want ErrInvalidMontage", name, err)
		}
	}
}

// The ticket's acceptance criterion: a ten-photo GIF plays the photos in
// the chosen order at the chosen speed.
func TestRenderAnimation_TenPhotosInOrder(t *testing.T) {
	t.Parallel()
	files := map[string][]byte{}
	var sources []MontageSource
	var colors []color.RGBA
	for i := range 10 {
		c := color.RGBA{R: uint8(i * 25), G: uint8(250 - i*25), B: 128, A: 0xff}
		name := "anim/" + string(rune('a'+i)) + ".jpg"
		files[name] = solidJPEG(t, 300, 200, c)
		sources = append(sources, MontageSource{RelPath: name})
		colors = append(colors, c)
	}
	registry, fsys := montageFS(t, files)
	result, err := RenderAnimation(RenderAnimationParams{
		Ctx: context.Background(), Registry: registry, Sources: sources, FrameDelay: 300 * time.Millisecond,
	})
	if err != nil {
		t.Fatal(err)
	}
	if result.RelPath != "anim/a animation.gif" {
		t.Errorf("path = %q", result.RelPath)
	}
	f, err := fsys.Open(context.Background(), result.RelPath)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	anim, err := gif.DecodeAll(f)
	if err != nil {
		t.Fatal(err)
	}
	if len(anim.Image) != 10 || anim.LoopCount != 0 {
		t.Fatalf("%d frames, loop count %d; want 10 looping forever", len(anim.Image), anim.LoopCount)
	}
	if b := anim.Image[0].Bounds(); b.Dx() != 300 || b.Dy() != 200 {
		t.Errorf("frame is %v, want the first photo's 300 × 200", b)
	}
	for i, frame := range anim.Image {
		if anim.Delay[i] != 30 {
			t.Errorf("frame %d delay = %d, want 30", i, anim.Delay[i])
		}
		if !nearAverage(frame, colors[i]) {
			t.Errorf("frame %d is not photo %d's color", i, i)
		}
	}
}

// nearAverage reports whether img averages to about want, which a dithered
// frame does where single pixels do not.
func nearAverage(img image.Image, want color.RGBA) bool {
	var r, g, b, n uint64
	bounds := img.Bounds()
	for y := bounds.Min.Y; y < bounds.Max.Y; y++ {
		for x := bounds.Min.X; x < bounds.Max.X; x++ {
			cr, cg, cb, _ := img.At(x, y).RGBA()
			r, g, b, n = r+uint64(cr>>8), g+uint64(cg>>8), b+uint64(cb>>8), n+1
		}
	}
	return near(color.RGBA{R: uint8(r / n), G: uint8(g / n), B: uint8(b / n), A: 0xff}, want)
}

// Bounce plays forward and back without repeating the ends; a photo the
// Quark cannot decode is left out, and too few left is an error.
func TestRenderAnimation_BounceAndSkip(t *testing.T) {
	t.Parallel()
	files := map[string][]byte{
		"a.jpg": solidJPEG(t, 40, 40, red), "b.jpg": solidJPEG(t, 40, 40, green),
		"c.jpg": solidJPEG(t, 40, 40, blue), "d.heic": []byte("heic"),
	}
	registry, fsys := montageFS(t, files)
	src := func(names ...string) []MontageSource {
		out := make([]MontageSource, len(names))
		for i, n := range names {
			out[i] = MontageSource{RelPath: n}
		}
		return out
	}
	result, err := RenderAnimation(RenderAnimationParams{
		Ctx: context.Background(), Registry: registry, Sources: src("a.jpg", "d.heic", "b.jpg", "c.jpg"),
		FrameDelay: 100 * time.Millisecond, Bounce: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(result.Skipped) != 1 || result.Skipped[0].RelPath != "d.heic" {
		t.Errorf("skipped = %v", result.Skipped)
	}
	f, err := fsys.Open(context.Background(), result.RelPath)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	anim, err := gif.DecodeAll(f)
	if err != nil {
		t.Fatal(err)
	}
	want := []color.RGBA{red, green, blue, green}
	if len(anim.Image) != len(want) {
		t.Fatalf("%d frames, want %d", len(anim.Image), len(want))
	}
	for i, c := range want {
		if !nearAverage(anim.Image[i], c) {
			t.Errorf("frame %d is not %v", i, c)
		}
	}

	_, err = RenderAnimation(RenderAnimationParams{
		Ctx: context.Background(), Registry: registry, Sources: src("a.jpg", "d.heic"), FrameDelay: time.Second,
	})
	if !errors.Is(err, ErrUndecodable) {
		t.Errorf("one frame left: err = %v, want ErrUndecodable", err)
	}
	_, err = RenderAnimation(RenderAnimationParams{
		Ctx: context.Background(), Registry: registry, Sources: src("a.jpg", "b.jpg"), FrameDelay: time.Millisecond,
	})
	if !errors.Is(err, ErrInvalidMontage) {
		t.Errorf("1 ms frames: err = %v, want ErrInvalidMontage", err)
	}
}

// conflictOnceVFS simulates a write race where Write drains the reader
// (as a temp-file staging VFS does) before returning vfs.ErrConflict once.
type conflictOnceVFS struct {
	vfs.VFS
	conflicted atomic.Bool
}

func (v *conflictOnceVFS) Write(ctx context.Context, p string, r io.Reader, opts vfs.WriteOptions) error {
	if opts.IfNoneMatch == "*" && v.conflicted.CompareAndSwap(false, true) {
		_, _ = io.Copy(io.Discard, r)
		return vfs.ErrConflict
	}
	return v.VFS.Write(ctx, p, r, opts)
}

func TestMontageDestWrite_ConflictRetriesWithFreshEncode(t *testing.T) {
	t.Parallel()
	_, mem := montageFS(t, map[string][]byte{"a collage.jpg": []byte("existing")})
	fsys := &conflictOnceVFS{VFS: mem}
	dest := montageDest{
		ctx:  context.Background(),
		fsys: fsys,
		stem: "a collage",
		ext:  ".jpg",
	}
	payload := solidJPEG(t, 16, 16, red)
	var encodes atomic.Int32
	gotPath, err := dest.write(func(w io.Writer) error {
		encodes.Add(1)
		_, err := w.Write(payload)
		return err
	})
	if err != nil {
		t.Fatalf("write: %v", err)
	}
	if gotPath != "a collage (2).jpg" {
		t.Fatalf("path = %q, want %q", gotPath, "a collage (2).jpg")
	}
	// Stat skips "a collage.jpg" without encoding; conflictOnceVFS forces one
	// retry on "a collage (1).jpg", then "a collage (2).jpg" succeeds.
	if got := encodes.Load(); got != 2 {
		t.Errorf("encode calls = %d, want 2", got)
	}
	written := readAll(t, mem, gotPath)
	if !bytes.Equal(written, payload) {
		t.Fatalf("written %d bytes, want %d valid bytes", len(written), len(payload))
	}
}

func TestCollageTileRect_NarrowTileWideBorder(t *testing.T) {
	t.Parallel()
	third := 1.0 / 3.0
	if r := collageTileRect(NormRect{0, 0, third, third}, 400, 400, 150); !r.Empty() {
		t.Errorf("3x3 tile at 400x400 with 150px border = %v, want empty", r)
	}
	if r := collageTileRect(NormRect{0, 0, 1, third}, 400, 400, 150); !r.Empty() {
		t.Errorf("narrow-height tile at 400x400 with 150px border = %v, want empty", r)
	}
}

func TestOpenMontagePhoto_RawUsesDecodeRawAndPreservesOrientation(t *testing.T) {
	t.Parallel()
	preview := tinyJPEG(t, 40, 20)
	raw := newTIFFFile(binary.LittleEndian, "II*\x00")
	off := raw.put(preview)
	entries := append([]rawEntry{{tiffTagOrientation, 3, 1, 6}}, jpegAt(off, preview)...)
	rawBytes := raw.setIFD0(raw.ifd(0, entries...))

	registry, _ := montageFS(t, map[string][]byte{"photo.dng": rawBytes})
	photo, err := openMontagePhoto(context.Background(), registry, nil, MontageSource{RelPath: "photo.dng"})
	if err != nil {
		t.Fatalf("openMontagePhoto: %v", err)
	}
	if photo.orientation != 6 {
		t.Errorf("orientation = %d, want 6", photo.orientation)
	}
	if w, h := photo.shownSize(); w != 20 || h != 40 {
		t.Errorf("shownSize = %dx%d, want 20x40", w, h)
	}
}
