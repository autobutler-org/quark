package chat_test

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"hash/crc32"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/autobutler-org/quark/internal/chat"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/gin-gonic/gin"
)

// emojiSecret stands in for a GPS position inside an upload's EXIF block.
const emojiSecret = "GPS-47.6205N-122.3493W"

// emojiHarness is the chat router with no database, which the emoji library
// does not use, over a data directory of its own. A request acts as an admin
// when its ?as= is admin.
type emojiHarness struct {
	engine  *gin.Engine
	events  <-chan eventbus.Event
	dataDir string
	dir     string
}

func newEmojiHarness(t *testing.T) emojiHarness {
	t.Helper()
	bus, events := testkit.NewEventBus(t)
	dataDir := t.TempDir()
	return emojiHarness{
		engine: testkit.NewTestEngine(
			testkit.WithPrincipalFunc(func(c *gin.Context) accessutil.Principal {
				return accessutil.Principal{UserID: 7, IsAdmin: c.Query("as") == "admin"}
			}),
			testkit.WithRouter(chat.NewRouter(chat.Deps{EventBus: bus, DataDir: dataDir})),
		),
		events:  events,
		dataDir: dataDir,
		dir:     chat.EmojiDir(dataDir),
	}
}

func emojiUpload(t *testing.T, name string, body []byte) *http.Request {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	part, err := mw.CreateFormFile("file", "dog.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := part.Write(body); err != nil {
		t.Fatal(err)
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPut, "/api/v1/chat/emoji/"+name, &buf)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	return req
}

func (h emojiHarness) put(t *testing.T, name string, body []byte) *httptest.ResponseRecorder {
	t.Helper()
	return testkit.Serve(h.engine, emojiUpload(t, name, body))
}

func (h emojiHarness) request(method, path string) *httptest.ResponseRecorder {
	return testkit.Serve(h.engine, httptest.NewRequest(method, "/api/v1/chat/emoji"+path, nil))
}

func (h emojiHarness) list(t *testing.T) []chat.Emoji {
	t.Helper()
	w := h.request(http.MethodGet, "")
	if w.Code != http.StatusOK {
		t.Fatalf("GET /chat/emoji = %d %s", w.Code, w.Body)
	}
	return testkit.DecodeJSON[chat.ListEmojiResult](t, w).Emoji
}

// seed stores n emoji named e000, e001, … straight on disk.
func (h emojiHarness) seed(t *testing.T, n int) {
	t.Helper()
	if err := os.MkdirAll(h.dir, 0o755); err != nil {
		t.Fatal(err)
	}
	for i := range n {
		if err := os.WriteFile(filepath.Join(h.dir, fmt.Sprintf("e%03d.png", i)), []byte("x"), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}

// expectChanged fails unless exactly one chat_emoji_changed was published,
// saying nothing about which emoji.
func (h emojiHarness) expectChanged(t *testing.T) {
	t.Helper()
	select {
	case e := <-h.events:
		if e.Kind != eventbus.EventChatEmojiChanged || e.Data != nil || e.Path != "" {
			t.Fatalf("event = %+v, want a bare chat_emoji_changed", e)
		}
	default:
		t.Fatal("no chat_emoji_changed published")
	}
	h.expectQuiet(t)
}

func (h emojiHarness) expectQuiet(t *testing.T) {
	t.Helper()
	select {
	case e := <-h.events:
		t.Fatalf("published %+v, want nothing", e)
	default:
	}
}

// expectStored fails unless the emoji directory holds exactly names: no
// refused upload, and no spool.
func (h emojiHarness) expectStored(t *testing.T, names ...string) {
	t.Helper()
	entries, err := os.ReadDir(h.dir)
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	var got []string
	for _, e := range entries {
		got = append(got, e.Name())
	}
	if !slices.Equal(got, names) {
		t.Fatalf("emoji directory holds %v, want %v", got, names)
	}
}

func encodePNG(t *testing.T, img image.Image) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := png.Encode(&buf, img); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func solidPNG(t *testing.T, w, h int, c color.Color) []byte {
	t.Helper()
	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.Set(x, y, c)
		}
	}
	return encodePNG(t, img)
}

// sidewaysJPEG is a w × h JPEG, its left half red and its right half blue,
// whose EXIF says to turn it a quarter clockwise and carries emojiSecret.
func sidewaysJPEG(t *testing.T, w, h int) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			c := color.RGBA{R: 255, A: 255}
			if x >= w/2 {
				c = color.RGBA{B: 255, A: 255}
			}
			img.Set(x, y, c)
		}
	}
	var enc bytes.Buffer
	if err := jpeg.Encode(&enc, img, nil); err != nil {
		t.Fatal(err)
	}
	// A little-endian TIFF header and an IFD whose one entry is Orientation
	// (0x0112), a SHORT, 6.
	payload := []byte("Exif\x00\x00II*\x00\x08\x00\x00\x00\x01\x00\x12\x01\x03\x00\x01\x00\x00\x00\x06\x00\x00\x00\x00\x00\x00\x00")
	payload = append(payload, emojiSecret...)
	segment := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(segment[2:], uint16(len(payload)+2))
	raw := enc.Bytes()
	return slices.Concat(raw[:2], segment, payload, raw[2:])
}

// bombPNG is the signature and header of a PNG claiming w × h pixels.
func bombPNG(w, h uint32) []byte {
	ihdr := binary.BigEndian.AppendUint32([]byte("IHDR"), w)
	ihdr = binary.BigEndian.AppendUint32(ihdr, h)
	ihdr = append(ihdr, 8, 6, 0, 0, 0)
	out := append([]byte("\x89PNG\r\n\x1a\n\x00\x00\x00\x0d"), ihdr...)
	return binary.BigEndian.AppendUint32(out, crc32.ChecksumIEEE(ihdr))
}

func TestEmoji_AddListGetRemove(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	if w := h.request(http.MethodGet, ""); w.Code != http.StatusOK || strings.TrimSpace(w.Body.String()) != `{"emoji":[]}` {
		t.Fatalf("empty library = %d %s", w.Code, w.Body)
	}

	// "our" sorts before "our-dog" by name, after it by file name.
	var dog chat.Emoji
	for _, name := range []string{"our-dog", "our", "a_1"} {
		w := h.put(t, name, solidPNG(t, 64, 64, color.NRGBA{R: 200, A: 255}))
		if w.Code != http.StatusOK {
			t.Fatalf("PUT %s = %d %s", name, w.Code, w.Body)
		}
		h.expectChanged(t)
		if name == "our-dog" {
			dog = testkit.DecodeJSON[chat.Emoji](t, w)
		}
	}
	if dog.Name != "our-dog" || dog.UpdatedAt == 0 {
		t.Fatalf("PUT answered %+v", dog)
	}
	listed := h.list(t)
	var names []string
	for _, e := range listed {
		names = append(names, e.Name)
	}
	if !slices.Equal(names, []string{"a_1", "our", "our-dog"}) || listed[2] != dog {
		t.Fatalf("list = %+v, want a_1, our, %+v", listed, dog)
	}

	// The list says a name and a version, and never who added it.
	var raw struct{ Emoji []map[string]any }
	if err := json.Unmarshal(h.request(http.MethodGet, "").Body.Bytes(), &raw); err != nil {
		t.Fatal(err)
	}
	if len(raw.Emoji[0]) != 2 {
		t.Errorf("a listed emoji carries %v, want name and updatedAt alone", raw.Emoji[0])
	}

	for query, want := range map[string]string{
		"":                                    "no-cache",
		fmt.Sprintf("?v=%d", dog.UpdatedAt):   photos.Immutable,
		fmt.Sprintf("?v=%d", dog.UpdatedAt-1): "no-cache",
	} {
		got := h.request(http.MethodGet, "/our-dog"+query)
		if got.Code != http.StatusOK || got.Header().Get("Content-Type") != "image/png" || got.Header().Get("Cache-Control") != want {
			t.Errorf("GET%s = %d %v, want 200 image/png %q", query, got.Code, got.Header(), want)
		}
	}
	req := httptest.NewRequest(http.MethodGet, "/api/v1/chat/emoji/our-dog", nil)
	req.Header.Set("If-None-Match", h.request(http.MethodGet, "/our-dog").Header().Get("ETag"))
	if got := testkit.Serve(h.engine, req); got.Code != http.StatusNotModified {
		t.Errorf("GET with a matching If-None-Match = %d, want 304", got.Code)
	}

	if w := h.request(http.MethodDelete, "/our-dog"); w.Code != http.StatusForbidden {
		t.Errorf("DELETE by a member = %d, want 403", w.Code)
	}
	if w := h.request(http.MethodDelete, "/gone"); w.Code != http.StatusForbidden {
		t.Errorf("DELETE of a missing emoji by a member = %d, want 403", w.Code)
	}
	h.expectQuiet(t)
	if w := h.request(http.MethodDelete, "/our-dog?as=admin"); w.Code != http.StatusNoContent {
		t.Fatalf("DELETE by an admin = %d %s, want 204", w.Code, w.Body)
	}
	h.expectChanged(t)
	for _, req := range []struct{ method, path string }{
		{http.MethodGet, "/our-dog"},
		{http.MethodGet, "/..%2Four"},
		{http.MethodDelete, "/our-dog?as=admin"},
		{http.MethodDelete, "/BAD?as=admin"},
	} {
		if w := h.request(req.method, req.path); w.Code != http.StatusNotFound {
			t.Errorf("%s %s = %d, want 404", req.method, req.path, w.Code)
		}
	}
	h.expectQuiet(t)
	h.expectStored(t, "a_1.png", "our.png")
}

// TestEmoji_ShrinksKeepingProportions: a stored emoji fits 128 × 128, is
// never cropped or enlarged, and is a PNG whatever was uploaded.
func TestEmoji_ShrinksKeepingProportions(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	red := color.NRGBA{R: 255, A: 255}
	for name, tc := range map[string]struct {
		body []byte
		w, h int
	}{
		"wide":   {solidPNG(t, 1000, 500, red), 128, 64},
		"tall":   {solidPNG(t, 300, 600, red), 64, 128},
		"small":  {solidPNG(t, 20, 10, red), 20, 10},
		"sliver": {solidPNG(t, 4000, 1, red), 128, 1},
		"photo":  {sidewaysJPEG(t, 4000, 3000), 96, 128},
	} {
		if w := h.put(t, name, tc.body); w.Code != http.StatusOK {
			t.Errorf("PUT %s = %d %s", name, w.Code, w.Body)
			continue
		}
		got, err := png.DecodeConfig(h.request(http.MethodGet, "/"+name).Body)
		if err != nil || got.Width != tc.w || got.Height != tc.h {
			t.Errorf("%s is stored %d × %d (err %v), want %d × %d", name, got.Width, got.Height, err, tc.w, tc.h)
		}
	}
}

// TestEmoji_TakesAnIPhonePhoto: a phone's HEIC is shrunk like any other photo.
func TestEmoji_TakesAnIPhonePhoto(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	heic, err := os.ReadFile("../photos/testdata/formats/heic/photo.heic")
	if err != nil {
		t.Fatal(err)
	}
	if w := h.put(t, "photo", heic); w.Code != http.StatusOK {
		t.Fatalf("PUT = %d %s", w.Code, w.Body)
	}
	got, err := png.DecodeConfig(h.request(http.MethodGet, "/photo").Body)
	if err != nil || max(got.Width, got.Height) > chat.EmojiSize {
		t.Errorf("stored %d × %d (err %v), want a PNG within 128 × 128", got.Width, got.Height, err)
	}
}

func TestEmoji_KeepsTransparency(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	img := image.NewNRGBA(image.Rect(0, 0, 512, 512))
	for y := range 512 {
		for x := range 256 {
			img.Set(x, y, color.NRGBA{G: 255, A: 255})
		}
	}
	if w := h.put(t, "half", encodePNG(t, img)); w.Code != http.StatusOK {
		t.Fatalf("PUT = %d %s", w.Code, w.Body)
	}
	got, err := png.Decode(h.request(http.MethodGet, "/half").Body)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, a := got.At(20, 64).RGBA(); a != 0xffff {
		t.Errorf("the painted half has alpha %#x, want opaque", a)
	}
	if _, _, _, a := got.At(108, 64).RGBA(); a != 0 {
		t.Errorf("the empty half has alpha %#x, want transparent", a)
	}
}

// TestEmoji_DropsExifAndTurnsUpright: the orientation is applied to the
// pixels, and nothing of the upload's EXIF is stored.
func TestEmoji_DropsExifAndTurnsUpright(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	upload := sidewaysJPEG(t, 640, 320)
	if !bytes.Contains(upload, []byte(emojiSecret)) {
		t.Fatal("test upload lost its EXIF")
	}
	if w := h.put(t, "dog", upload); w.Code != http.StatusOK {
		t.Fatalf("PUT = %d %s", w.Code, w.Body)
	}
	stored := h.request(http.MethodGet, "/dog").Body.Bytes()
	for _, leak := range []string{emojiSecret, "Exif", "eXIf"} {
		if bytes.Contains(stored, []byte(leak)) {
			t.Errorf("the stored emoji still carries %q", leak)
		}
	}
	img, err := png.Decode(bytes.NewReader(stored))
	if err != nil {
		t.Fatal(err)
	}
	// Turned a quarter clockwise, the red left half is on top.
	if r, _, b, _ := img.At(32, 20).RGBA(); img.Bounds().Dx() != 64 || r < b {
		t.Errorf("bounds %v, top red %#x blue %#x: want 64 × 128 with red on top", img.Bounds(), r, b)
	}
}

// TestEmoji_Refusals: each refusal has its own status and message, stores
// nothing and tells nobody.
func TestEmoji_Refusals(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	ok := solidPNG(t, 8, 8, color.NRGBA{R: 1, A: 255})
	h.seed(t, 1)

	messages := map[string]string{}
	refused := func(what, name string, body []byte, want int) {
		t.Helper()
		w := h.put(t, name, body)
		if w.Code != want {
			t.Errorf("%s = %d %s, want %d", what, w.Code, w.Body, want)
		}
		messages[w.Body.String()] = what
		h.expectQuiet(t)
	}
	refused("a taken name", "e000", ok, http.StatusConflict)
	refused("not an image", "dog", []byte("%PDF-1.7 not a picture"), http.StatusBadRequest)
	refused("10 MiB + 1", "dog", make([]byte, avatarutil.MaxUploadBytes+1), http.StatusRequestEntityTooLarge)
	refused("400 megapixels", "dog", bombPNG(20000, 20000), http.StatusRequestEntityTooLarge)
	for _, name := range []string{"a", strings.Repeat("a", 33), "Dog", "our.dog", "our%20dog", "caf%C3%A9", "dog%0A"} {
		refused("a malformed name", name, ok, http.StatusBadRequest)
	}
	h.expectStored(t, "e000.png")

	h.seed(t, chat.MaxEmoji)
	refused("the 201st", "dog", ok, http.StatusConflict)
	if len(messages) != 6 {
		t.Errorf("6 kinds of refusal gave %d messages: %v", len(messages), messages)
	}
	if got := len(h.list(t)); got != chat.MaxEmoji {
		t.Errorf("the library holds %d, want %d", got, chat.MaxEmoji)
	}

	req := httptest.NewRequest(http.MethodPut, "/api/v1/chat/emoji/dog", strings.NewReader("x"))
	if w := testkit.Serve(h.engine, req); w.Code != http.StatusBadRequest {
		t.Errorf("PUT without multipart = %d, want 400", w.Code)
	}
}

// putAll uploads every body at once, each under its own name, and returns the
// statuses in order.
func (h emojiHarness) putAll(t *testing.T, names []string, bodies [][]byte) []int {
	t.Helper()
	codes := make([]int, len(names))
	var wg sync.WaitGroup
	for i, name := range names {
		req := emojiUpload(t, name, bodies[i])
		wg.Go(func() { codes[i] = testkit.Serve(h.engine, req).Code })
	}
	wg.Wait()
	return codes
}

// TestEmoji_RacingAddsNeverOverwrite: of several uploads racing for one name
// exactly one is stored, and it is the one that was told so.
func TestEmoji_RacingAddsNeverOverwrite(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	const n = 8
	var names []string
	var bodies [][]byte
	for i := range n {
		names = append(names, "dog")
		bodies = append(bodies, solidPNG(t, 200, 200, color.NRGBA{R: uint8(i * 30), A: 255}))
	}
	codes := h.putAll(t, names, bodies)
	winner := slices.Index(codes, http.StatusOK)
	if winner < 0 {
		t.Fatalf("no upload won: %v", codes)
	}
	for i, code := range codes {
		if i != winner && code != http.StatusConflict {
			t.Errorf("upload %d = %d, want 409 (winner %d)", i, code, winner)
		}
	}
	img, err := png.Decode(h.request(http.MethodGet, "/dog").Body)
	if err != nil {
		t.Fatal(err)
	}
	if r, _, _, _ := img.At(64, 64).RGBA(); int(r>>8) != winner*30 {
		t.Errorf("stored red %d, want the winner's %d", r>>8, winner*30)
	}
	h.expectStored(t, "dog.png")
	h.expectChanged(t)
}

func TestEmoji_RacingAddsStopAtTheLimit(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	h.seed(t, chat.MaxEmoji-1)
	body := solidPNG(t, 8, 8, color.NRGBA{A: 255})
	codes := h.putAll(t, []string{"aa", "bb", "cc", "dd"}, [][]byte{body, body, body, body})
	slices.Sort(codes)
	if !slices.Equal(codes, []int{200, 409, 409, 409}) {
		t.Errorf("racing for the last place = %v, want one 200", codes)
	}
}

func TestRemoveAllEmoji(t *testing.T) {
	t.Parallel()
	h := newEmojiHarness(t)
	h.seed(t, 2)
	if err := chat.RemoveAllEmoji(h.dataDir); err != nil {
		t.Fatal(err)
	}
	if got := h.list(t); len(got) != 0 {
		t.Errorf("list after RemoveAllEmoji = %v", got)
	}
}
