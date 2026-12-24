package server

// cspell:ignore webm vorbis

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"math"
	"mime/multipart"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/server/middleware"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/authutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/iosemutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/settingsutil"
	"github.com/gin-gonic/gin"
)

// The video journey (#3413): what a user does with a video, end to end,
// through the whole server as it is mounted at boot, over a real files
// directory, a migrated database and the real job queue. Each piece has its
// own tests; these prove a video survives all of them in a row, and that a
// thumbnail or metadata cached for one file's bytes never serves another's.
//
// The fixtures are sprocket's corpus, the same files the videos contract
// tests (#3412) read, so the probe values below are those tests' golden
// values. PATH is empty throughout: nothing the device renders may come from
// an external decoder (#2378).

// journeyFixtures is where the corpus lives.
var journeyFixtures = filepath.Join("..", "videos", "testdata")

// journeyProbe is what GET /videos/metadata reports for a corpus file, in the
// contract tests' units.
type journeyProbe struct {
	duration   float64
	videoCodec string
	audioCodec string
	rotation   int
}

var journeyProbes = map[string]journeyProbe{
	"av1-opus.webm":     {2.008, "av1", "opus", 0},
	"vp8-vorbis.webm":   {2.021, "vp8", "vorbis", 0},
	"h264-gop12.mp4":    {3, "h264", "aac", 0},
	"hevc-aac-8bit.mov": {2, "hevc", "aac", 0},
	// sprocket's rotate-90.mp4 is stored 128x72 and turned a quarter
	// clockwise, which ffprobe reports counterclockwise.
	"rotate-90.mp4": {2, "h264", "aac", 270},
	"h264-aac.mkv":  {2.021, "h264", "aac", 0},
	"h264-aac.ts":   {2.021, "h264", "aac", 0},
}

// journey is the whole server, signed in as an admin and as a member.
type journey struct {
	engine   *gin.Engine
	filesDir string
	cacheDir string
	database *db.DatabaseSqlc
	events   <-chan eventbus.Event
	admin    string
	member   string
}

func newJourney(t *testing.T) *journey {
	t.Helper()
	storage := testkit.NewSystemStorage(t)
	// Nothing on PATH: the device renders with what is compiled in or not
	// at all.
	t.Setenv("PATH", t.TempDir())
	ctx := context.Background()
	database := dbtest.NewDB(t)
	if _, err := authutil.Setup(ctx, authutil.SetupParams{
		Database: database, Files: storage.Files, Username: "admin",
		AuthKey: dbtest.AuthKey("admin-password"), SaltSecret: dbtest.SaltSecret,
	}); err != nil {
		t.Fatalf("authutil.Setup: %v", err)
	}
	hash, err := authutil.HashKey(dbtest.AuthKey("member-password"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := database.Queries.CreateUser(ctx, db.CreateUserParams{Username: "member", AuthKeyHash: hash}); err != nil {
		t.Fatal(err)
	}

	deps := NewDeps()
	deps.Database = database
	deps.Settings = settingsutil.NewStore(database.Queries)
	deps.StorageService = storage.Service
	deps.VFSRegistry = storage.Registry
	deps.EventBus = eventbus.New()
	deps.IOSemaphore = iosemutil.New()
	deps.JobQueue = jobutil.NewQueue(jobutil.NewQueueParams{Database: database, EventBus: deps.EventBus})
	deps.WithChatPresence(ChatPresenceGrace)
	// The two video job kinds, registered as setupServices does at boot.
	deps.JobQueue.Register(jobutil.RegisterParams{
		Kind: videos.Kind,
		Handler: videos.NewHandler(videos.NewHandlerParams{
			Storage: storage.Service, Registry: storage.Registry, Database: database, EventBus: deps.EventBus,
		}),
	})
	deps.JobQueue.Register(jobutil.RegisterParams{
		Kind: videos.TrimKind,
		Handler: videos.NewTrimHandler(videos.NewTrimHandlerParams{
			Storage: storage.Service, Registry: storage.Registry, Database: database, EventBus: deps.EventBus,
		}),
	})
	deps.JobQueue.Register(jobutil.RegisterParams{
		Kind: videos.EditKind,
		Handler: videos.NewEditHandler(videos.NewEditHandlerParams{
			Storage: storage.Service, Registry: storage.Registry, Database: database, EventBus: deps.EventBus, Edits: deps.VideoEdits,
		}),
	})
	events, unsubscribe := deps.EventBus.Subscribe("video-journey")
	t.Cleanup(unsubscribe)

	gin.SetMode(gin.TestMode)
	engine := gin.New()
	policies := serverutil.NewRoutePolicies()
	middleware.Use(engine, deps.MiddlewareConfig(policies))
	setupRouters(engine, nil, deps, policies)

	runCtx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() {
		defer close(done)
		deps.JobQueue.Run(runCtx)
	}()
	// Registered after dbtest's cleanup, so it runs first: the worker and
	// whatever the requests left running stop before the database closes.
	t.Cleanup(func() {
		cancel()
		<-done
		deps.Background.Wait()
	})

	cacheDir, err := photos.CacheDir()
	if err != nil {
		t.Fatal(err)
	}
	j := &journey{
		engine: engine, filesDir: storage.FilesPath, cacheDir: cacheDir,
		database: database, events: events,
	}
	j.admin = j.login(t, "admin")
	j.member = j.login(t, "member")
	return j
}

func (j *journey) login(t *testing.T, username string) string {
	t.Helper()
	body, _ := json.Marshal(map[string]string{"username": username, "authKey": dbtest.AuthKey(username + "-password")})
	w := j.do(http.MethodPost, "/api/v0/auth/login", "", bytes.NewReader(body), "application/json", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("login %s = %d: %s", username, w.Code, w.Body.String())
	}
	var out struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil || out.Token == "" {
		t.Fatalf("login %s answered %s: %v", username, w.Body.String(), err)
	}
	return out.Token
}

func (j *journey) do(method, target, token string, body io.Reader, contentType string, header http.Header) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, target, body)
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	for k, v := range header {
		req.Header[k] = v
	}
	w := httptest.NewRecorder()
	j.engine.ServeHTTP(w, req)
	return w
}

// get is a GET as the admin.
func (j *journey) get(target string) *httptest.ResponseRecorder {
	return j.do(http.MethodGet, target, j.admin, nil, "", nil)
}

func (j *journey) json(t *testing.T, method, target, token string, body any) *httptest.ResponseRecorder {
	t.Helper()
	encoded, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	return j.do(method, target, token, bytes.NewReader(encoded), "application/json", nil)
}

func fixture(t *testing.T, name string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(journeyFixtures, name))
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func sum(b []byte) string {
	s := sha256.Sum256(b)
	return hex.EncodeToString(s[:])
}

// onDisk is the hash of the file at rel, or "" when there is none.
func (j *journey) onDisk(t *testing.T, rel string) string {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(j.filesDir, filepath.FromSlash(rel)))
	if os.IsNotExist(err) {
		return ""
	}
	if err != nil {
		t.Fatal(err)
	}
	return sum(b)
}

// part is one part of a multipart upload.
type part struct {
	form, name string
	data       []byte
}

// upload posts parts to POST /files/upload/<dir> as the admin.
func (j *journey) upload(t *testing.T, dir, query string, parts ...part) {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	for _, p := range parts {
		w, err := mw.CreateFormFile(p.form, p.name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(p.data); err != nil {
			t.Fatal(err)
		}
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	w := j.do(http.MethodPost, "/api/v0/files/upload/"+dir+query, j.admin, &buf, mw.FormDataContentType(), nil)
	if w.Code != http.StatusOK {
		t.Fatalf("upload to %s = %d: %s", dir, w.Code, w.Body.String())
	}
}

// resumable sends data through an upload session in chunks of chunk bytes,
// the way the client sends a large file, and returns where it landed.
func (j *journey) resumable(t *testing.T, dir, name string, data []byte, chunk int, overwrite bool) string {
	t.Helper()
	w := j.json(t, http.MethodPost, "/api/v0/files/upload-session", j.admin, map[string]any{
		"rootDir": dir, "fileName": name, "totalSize": len(data), "sha256": sum(data), "overwrite": overwrite,
	})
	if w.Code != http.StatusOK {
		t.Fatalf("open session for %s = %d: %s", name, w.Code, w.Body.String())
	}
	var session struct {
		SessionID string `json:"sessionId"`
		Path      string `json:"path"`
		Complete  bool   `json:"complete"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &session); err != nil || session.SessionID == "" {
		t.Fatalf("open session answered %s: %v", w.Body.String(), err)
	}
	id := session.SessionID
	for start := 0; start < len(data); start += chunk {
		end := min(start+chunk, len(data))
		header := http.Header{"Content-Range": {fmt.Sprintf("bytes %d-%d/%d", start, end-1, len(data))}}
		w := j.do(http.MethodPut, "/api/v0/files/upload-session/"+id, j.admin, bytes.NewReader(data[start:end]), "application/octet-stream", header)
		if w.Code != http.StatusOK {
			t.Fatalf("chunk %d-%d of %s = %d: %s", start, end, name, w.Code, w.Body.String())
		}
		if err := json.Unmarshal(w.Body.Bytes(), &session); err != nil {
			t.Fatal(err)
		}
	}
	if !session.Complete || session.Path == "" {
		t.Fatalf("the last chunk of %s left the session %+v, want it complete with a path", name, session)
	}
	return strings.TrimPrefix(session.Path, "/")
}

// metadata is GET /videos/metadata for rel, checked against the probe of the
// corpus file its bytes are.
func (j *journey) metadata(t *testing.T, rel, corpus string) videos.VideoMetadataJSON {
	t.Helper()
	w := j.get("/api/v0/videos/metadata?relPath=" + url.QueryEscape(rel))
	if w.Code != http.StatusOK {
		t.Fatalf("metadata of %s = %d: %s", rel, w.Code, w.Body.String())
	}
	var got videos.VideoMetadataJSON
	if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	want, ok := journeyProbes[corpus]
	if !ok {
		return got
	}
	if got.Duration != want.duration || got.VideoCodec != want.videoCodec || got.AudioCodec != want.audioCodec ||
		got.Rotation != want.rotation || got.Width != 128 || got.Height != 72 || got.FileName != path.Base(rel) {
		t.Errorf("metadata of %s = %+v, want %s's %+v at 128x72", rel, got, corpus, want)
	}
	return got
}

// thumb is a thumbnail response with its body hashed.
type thumb struct {
	code int
	etag string
	hash string
	body []byte
}

func (j *journey) thumbnail(t *testing.T, rel, size string) thumb {
	t.Helper()
	w := j.get("/api/v0/thumbnails/" + rel + "?size=" + size)
	if w.Code >= http.StatusInternalServerError {
		t.Fatalf("thumbnail of %s = %d: %s", rel, w.Code, w.Body.String())
	}
	return thumb{code: w.Code, etag: w.Header().Get("ETag"), hash: sum(w.Body.Bytes()), body: w.Body.Bytes()}
}

// jpegThumb checks a thumbnail is a JPEG of edge x edge and returns it.
func (j *journey) jpegThumb(t *testing.T, rel, size string, edge int) thumb {
	t.Helper()
	got := j.thumbnail(t, rel, size)
	if got.code != http.StatusOK {
		t.Fatalf("thumbnail %s of %s = %d, want 200: %s", size, rel, got.code, got.body)
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(got.body))
	if err != nil || format != "jpeg" || cfg.Width != edge || cfg.Height != edge {
		t.Fatalf("thumbnail %s of %s is %s %dx%d (%v), want a %dx%d JPEG", size, rel, format, cfg.Width, cfg.Height, err, edge, edge)
	}
	return got
}

// clientRenderReason checks a thumbnail is the 404 that asks a client to
// render one, and returns its reason.
func (j *journey) clientRenderReason(t *testing.T, rel string) string {
	t.Helper()
	got := j.thumbnail(t, rel, "sm")
	var body struct {
		ClientRender bool   `json:"clientRender"`
		Reason       string `json:"reason"`
	}
	if got.code != http.StatusNotFound || json.Unmarshal(got.body, &body) != nil || !body.ClientRender {
		t.Fatalf("thumbnail of %s = %d %s, want a 404 asking for a client render", rel, got.code, got.body)
	}
	return body.Reason
}

// solidJPEG is a client-rendered thumbnail: one color, long edge 400.
func solidJPEG(t *testing.T, c color.RGBA) []byte {
	t.Helper()
	img := image.NewRGBA(image.Rect(0, 0, 400, 225))
	for i := 0; i < len(img.Pix); i += 4 {
		img.Pix[i], img.Pix[i+1], img.Pix[i+2], img.Pix[i+3] = c.R, c.G, c.B, 255
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

var (
	red  = color.RGBA{R: 220, G: 20, B: 20}
	blue = color.RGBA{R: 20, G: 20, B: 220}
)

// centerIs checks the middle pixel of a thumbnail is near c, so a served
// thumbnail is known to be the one a client rendered, not some other.
func centerIs(t *testing.T, what string, th thumb, c color.RGBA) {
	t.Helper()
	img, err := jpeg.Decode(bytes.NewReader(th.body))
	if err != nil {
		t.Fatalf("%s: %v", what, err)
	}
	b := img.Bounds()
	r, g, bl, _ := img.At(b.Dx()/2, b.Dy()/2).RGBA()
	near := func(got uint32, want uint8) bool { return math.Abs(float64(got>>8)-float64(want)) < 30 }
	if !near(r, c.R) || !near(g, c.G) || !near(bl, c.B) {
		t.Errorf("%s: center pixel is %d,%d,%d, want about %d,%d,%d", what, r>>8, g>>8, bl>>8, c.R, c.G, c.B)
	}
}

// putThumbnail is the client's PUT of a thumbnail it rendered.
func (j *journey) putThumbnail(t *testing.T, rel string, data []byte) {
	t.Helper()
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	w, err := mw.CreateFormFile("thumbnail", "thumbnail.jpg")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := w.Write(data); err != nil {
		t.Fatal(err)
	}
	if err := mw.Close(); err != nil {
		t.Fatal(err)
	}
	if got := j.do(http.MethodPut, "/api/v0/thumbnails/"+rel, j.admin, &buf, mw.FormDataContentType(), nil); got.Code != http.StatusNoContent {
		t.Fatalf("PUT thumbnail of %s = %d: %s", rel, got.Code, got.Body.String())
	}
}

// cacheEntries is how many entries the thumbnail cache holds.
func (j *journey) cacheEntries(t *testing.T) int {
	t.Helper()
	entries, err := os.ReadDir(j.cacheDir)
	if err != nil {
		t.Fatal(err)
	}
	return len(entries)
}

// listing is the names GET /files lists in dir, with their sizes.
func (j *journey) listing(t *testing.T, dir string) map[string]int64 {
	t.Helper()
	w := j.get("/api/v0/files?rootDir=" + url.QueryEscape(dir))
	if w.Code != http.StatusOK {
		t.Fatalf("list %s = %d: %s", dir, w.Code, w.Body.String())
	}
	var nodes []struct {
		Name  string `json:"name"`
		Size  int64  `json:"size"`
		IsDir bool   `json:"isDir"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &nodes); err != nil {
		t.Fatal(err)
	}
	out := map[string]int64{}
	for _, n := range nodes {
		if !n.IsDir {
			out[n.Name] = n.Size
		}
	}
	return out
}

// library is the videos GET /photos lists, by path.
func (j *journey) library(t *testing.T) map[string]photos.PhotoSummary {
	t.Helper()
	w := j.get("/api/v0/photos?includeVideos=true&limit=200")
	if w.Code != http.StatusOK {
		t.Fatalf("photos = %d: %s", w.Code, w.Body.String())
	}
	var body struct {
		Photos []photos.PhotoSummary `json:"photos"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	out := map[string]photos.PhotoSummary{}
	for _, p := range body.Photos {
		out[p.RelPath] = p
	}
	return out
}

// rangeOf fetches [start, end] of rel through GET /files/download and checks
// it is a 206 carrying exactly those bytes of want.
func (j *journey) rangeOf(t *testing.T, rel string, want []byte, start, end int) {
	t.Helper()
	header := http.Header{"Range": {fmt.Sprintf("bytes=%d-%d", start, end)}}
	w := j.do(http.MethodGet, "/api/v0/files/download?filePath="+url.QueryEscape(rel), j.admin, nil, "", header)
	if w.Code != http.StatusPartialContent {
		t.Fatalf("range %d-%d of %s = %d, want 206", start, end, rel, w.Code)
	}
	if cr, wantCR := w.Header().Get("Content-Range"), fmt.Sprintf("bytes %d-%d/%d", start, end, len(want)); cr != wantCR {
		t.Errorf("range of %s: Content-Range = %q, want %q", rel, cr, wantCR)
	}
	if !bytes.Equal(w.Body.Bytes(), want[start:end+1]) {
		t.Errorf("range %d-%d of %s is not the file's bytes there", start, end, rel)
	}
}

// playsThrough checks rel streams as the player reads it: its head, a slice
// from its middle, and its tail, each a 206 of the bytes on disk.
func (j *journey) playsThrough(t *testing.T, rel string) {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(j.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	n := len(data)
	j.rangeOf(t, rel, data, 0, 4095)
	j.rangeOf(t, rel, data, n/2, n/2+8191)
	j.rangeOf(t, rel, data, n-1024, n-1)
}

// trim posts a trim as the admin and waits for its job, returning the clip.
func (j *journey) trim(t *testing.T, rel string, startMs, endMs int64) (int64, string) {
	t.Helper()
	w := j.json(t, http.MethodPost, "/api/v0/videos/trim", j.admin, map[string]any{"relPath": rel, "startMs": startMs, "endMs": endMs})
	if w.Code != http.StatusAccepted {
		t.Fatalf("trim %s = %d: %s", rel, w.Code, w.Body.String())
	}
	var queued struct {
		JobID int64 `json:"jobId"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &queued); err != nil || queued.JobID == 0 {
		t.Fatalf("trim answered %s: %v", w.Body.String(), err)
	}
	job := j.waitForJob(t, queued.JobID)
	var detail videos.TrimJobDetail
	if err := json.Unmarshal(job.Detail, &detail); err != nil || detail.RelPath == "" {
		t.Fatalf("trim job detail %s names no clip: %v", job.Detail, err)
	}
	return queued.JobID, detail.RelPath
}

func (j *journey) waitForJob(t *testing.T, id int64) jobutil.Job {
	t.Helper()
	deadline := time.Now().Add(30 * time.Second)
	for {
		w := j.get(fmt.Sprintf("/api/v0/jobs/%d", id))
		var job jobutil.Job
		if w.Code != http.StatusOK || json.Unmarshal(w.Body.Bytes(), &job) != nil {
			t.Fatalf("GET /jobs/%d = %d: %s", id, w.Code, w.Body.String())
		}
		switch {
		case job.Status == jobutil.StatusCompleted:
			return job
		case job.Status != jobutil.StatusPending && job.Status != jobutil.StatusRunning, time.Now().After(deadline):
			t.Fatalf("job %d = %+v, want completed", id, job)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// awaitUpload waits for the event that tells every open client a file
// appeared at rel, so a listing refreshes without the user reloading.
func (j *journey) awaitUpload(t *testing.T, rel string) {
	t.Helper()
	timeout := time.After(10 * time.Second)
	for {
		select {
		case e := <-j.events:
			if e.Kind == eventbus.EventUpload && strings.TrimPrefix(e.Path, "/") == rel {
				return
			}
		case <-timeout:
			t.Fatalf("no upload event for %s", rel)
		}
	}
}

// TestVideoJourney uploads videos the two ways a client does, browses to
// them, pictures each the way the device can (rendering AV1 and VP8 itself,
// taking a client's picture of H.264 and HEVC), plays them by range, and
// trims one twice.
func TestVideoJourney(t *testing.T) {
	j := newJourney(t)
	const dir = "Videos"

	// 1. Upload. One multipart request carries three videos, a client
	// thumbnail for the H.264 one and a part that is not a JPEG for the VP8
	// one; the bad part is skipped and every file still lands. The HEVC
	// file, the rotated one and the corrupt one come through a resumable
	// session in small chunks.
	j.upload(t, dir, "",
		part{"files", "av1-opus.webm", fixture(t, "av1-opus.webm")},
		part{"files", "vp8-vorbis.webm", fixture(t, "vp8-vorbis.webm")},
		part{"thumbnail", "vp8-vorbis.webm", []byte("not a jpeg")},
		part{"files", "h264-gop12.mp4", fixture(t, "h264-gop12.mp4")},
		part{"thumbnail", "h264-gop12.mp4", solidJPEG(t, red)},
		part{"files", "h264-aac.mkv", fixture(t, "h264-aac.mkv")},
		part{"files", "h264-aac.ts", fixture(t, "h264-aac.ts")},
	)
	corrupt := fixture(t, "h264-gop12.mp4")[:4096]
	for _, f := range []struct {
		name string
		data []byte
	}{
		{"hevc-aac-8bit.mov", fixture(t, "hevc-aac-8bit.mov")},
		{"rotate-90.mp4", fixture(t, "rotate-90.mp4")},
		{"corrupt.mp4", corrupt},
	} {
		if got := j.resumable(t, dir, f.name, f.data, 4096, false); got != dir+"/"+f.name {
			t.Errorf("session for %s landed at %s", f.name, got)
		}
	}
	for name := range journeyProbes {
		rel := dir + "/" + name
		if j.onDisk(t, rel) != sum(fixture(t, name)) {
			t.Fatalf("%s did not land byte for byte", rel)
		}
		j.metadata(t, rel, name)
	}

	// 2. Browse. Files lists every upload at its size, and the library
	// lists each video as one, with its length; the corrupt file is listed
	// in Files and has no length to give.
	listed := j.listing(t, dir)
	library := j.library(t)
	for name := range journeyProbes {
		rel := dir + "/" + name
		if listed[name] != int64(len(fixture(t, name))) {
			t.Errorf("Files lists %s at %d bytes, want %d", name, listed[name], len(fixture(t, name)))
		}
		got, ok := library[rel]
		wantMs := int64(math.Round(journeyProbes[name].duration * 1000))
		if !ok || !got.IsVideo || got.Size != int64(len(fixture(t, name))) || math.Abs(float64(got.DurationMs-wantMs)) > 50 {
			t.Errorf("the library lists %s as %+v, want a video of %d bytes and about %dms", rel, got, len(fixture(t, name)), wantMs)
		}
	}
	if _, ok := listed["corrupt.mp4"]; !ok {
		t.Error("Files does not list corrupt.mp4")
	}
	if got := library[dir+"/corrupt.mp4"]; got.DurationMs != 0 {
		t.Errorf("the library gives corrupt.mp4 a length of %dms", got.DurationMs)
	}

	// 3. Thumbnails the device renders: every tier is a JPEG of its size,
	// the bad part sent with the VP8 file changed nothing, and asking again
	// is a cache hit, revalidated by the same ETag.
	for _, name := range []string{"av1-opus.webm", "vp8-vorbis.webm"} {
		rel := dir + "/" + name
		j.jpegThumb(t, rel, "sm", 96)
		j.jpegThumb(t, rel, "md", 240)
		first := j.jpegThumb(t, rel, "lg", 400)
		entries := j.cacheEntries(t)
		again := j.jpegThumb(t, rel, "lg", 400)
		if again.etag != first.etag || again.hash != first.hash || j.cacheEntries(t) != entries {
			t.Errorf("%s: a second request was not a cache hit", rel)
		}
		w := j.do(http.MethodGet, "/api/v0/thumbnails/"+rel+"?size=lg", j.admin, nil, "", http.Header{"If-None-Match": {first.etag}})
		if w.Code != http.StatusNotModified {
			t.Errorf("%s: revalidating by ETag = %d, want 304", rel, w.Code)
		}
	}

	// Thumbnails only a client can render. The H.264 file's came with its
	// upload; the HEVC and rotated ones ask for one, and serve it once PUT.
	centerIs(t, "the uploaded H.264 thumbnail", j.jpegThumb(t, dir+"/h264-gop12.mp4", "lg", 400), red)
	for _, name := range []string{"hevc-aac-8bit.mov", "rotate-90.mp4"} {
		rel := dir + "/" + name
		if reason := j.clientRenderReason(t, rel); reason != "unsupported" {
			t.Errorf("%s: reason = %q, want unsupported", rel, reason)
		}
		j.putThumbnail(t, rel, solidJPEG(t, blue))
		centerIs(t, rel+" after its PUT", j.jpegThumb(t, rel, "md", 240), blue)
	}

	// A corrupt file has no thumbnail, says why, and leaves nothing cached
	// that a later request would serve: asking again asks again.
	entries := j.cacheEntries(t)
	for range 3 {
		if reason := j.clientRenderReason(t, dir+"/corrupt.mp4"); reason != "unreadable" {
			t.Errorf("corrupt.mp4: reason = %q, want unreadable", reason)
		}
	}
	if got := j.cacheEntries(t); got != entries {
		t.Errorf("corrupt.mp4 left %d cache entries behind", got-entries)
	}

	// 4. Playback: every container the player is handed streams by range.
	for _, name := range []string{"h264-gop12.mp4", "h264-aac.mkv", "h264-aac.ts", "av1-opus.webm"} {
		j.playsThrough(t, dir+"/"+name)
	}

	// 5. Trim, twice. Each clip lands beside the source under the next free
	// name, its upload event tells open clients to list it, and it probes,
	// plays and pictures as a video of its own. The source is unchanged.
	source := dir + "/av1-opus.webm"
	before := j.onDisk(t, source)
	sourceThumb := j.jpegThumb(t, source, "lg", 400)
	var clips []string
	var jobs []int64
	for range 2 {
		id, clip := j.trim(t, source, 100, 1500)
		j.awaitUpload(t, clip)
		clips, jobs = append(clips, clip), append(jobs, id)
	}
	if want := []string{dir + "/av1-opus_trimmed.webm", dir + "/av1-opus_trimmed_(1).webm"}; !slices.Equal(clips, want) {
		t.Fatalf("trims landed at %v, want %v", clips, want)
	}
	listed = j.listing(t, dir)
	for _, clip := range clips {
		if _, ok := listed[path.Base(clip)]; !ok {
			t.Errorf("Files does not list %s", clip)
		}
		got := j.metadata(t, clip, "")
		if got.VideoCodec != "av1" || got.AudioCodec != "opus" || got.Width != 128 || got.Height != 72 || math.Abs(got.Duration-1.4) > 0.1 {
			t.Errorf("%s probes as %+v, want 1.4s of AV1 and Opus at 128x72", clip, got)
		}
		j.playsThrough(t, clip)
		j.jpegThumb(t, clip, "lg", 400)
	}
	if j.onDisk(t, source) != before {
		t.Error("trimming changed the source")
	}
	if j.jpegThumb(t, source, "lg", 400).hash != sourceThumb.hash {
		t.Error("trimming changed the source's thumbnail")
	}

	// The trim jobs are the admin's: the member neither sees them listed
	// nor can read one.
	w := j.do(http.MethodGet, "/api/v0/jobs?kind="+videos.TrimKind, j.member, nil, "", nil)
	if w.Code != http.StatusOK {
		t.Fatalf("member GET /jobs = %d: %s", w.Code, w.Body.String())
	}
	var memberJobs []jobutil.Job
	if err := json.Unmarshal(w.Body.Bytes(), &memberJobs); err != nil {
		t.Fatal(err)
	}
	if len(memberJobs) != 0 {
		t.Errorf("the member sees jobs %+v", memberJobs)
	}
	for _, id := range jobs {
		if w := j.do(http.MethodGet, fmt.Sprintf("/api/v0/jobs/%d", id), j.member, nil, "", nil); w.Code != http.StatusNotFound {
			t.Errorf("member GET /jobs/%d = %d, want 404: %s", id, w.Code, w.Body.String())
		}
	}
}

// reference is the thumbnail the device renders for a corpus file it has
// never seen at any other path: what a thumbnail of those bytes looks like.
func (j *journey) reference(t *testing.T, name string) string {
	t.Helper()
	rel := "reference/" + name
	j.upload(t, "reference", "", part{"files", name, fixture(t, name)})
	return j.jpegThumb(t, rel, "lg", 400).hash
}

// TestVideoJourneyNeverServesStaleThumbnails replaces a pictured video's bytes
// every way a user can, and checks the thumbnail and metadata that follow are
// the new bytes', by content, never the old ones'.
func TestVideoJourneyNeverServesStaleThumbnails(t *testing.T) {
	j := newJourney(t)
	av1, vp8 := j.reference(t, "av1-opus.webm"), j.reference(t, "vp8-vorbis.webm")
	if av1 == vp8 {
		t.Fatal("the two fixtures picture the same, so nothing here could tell them apart")
	}
	const dir = "Clips"
	// pictured uploads name with the bytes of corpus, and caches its
	// thumbnail, checked to be that file's.
	pictured := func(t *testing.T, name, corpus, want string) string {
		t.Helper()
		j.upload(t, dir, "?overwrite=true", part{"files", name, fixture(t, corpus)})
		rel := dir + "/" + name
		if got := j.jpegThumb(t, rel, "lg", 400).hash; got != want {
			t.Fatalf("%s pictures as something other than %s", rel, corpus)
		}
		return rel
	}
	expect := func(t *testing.T, what, rel, corpus, want string) {
		t.Helper()
		j.metadata(t, rel, corpus)
		if got := j.jpegThumb(t, rel, "lg", 400).hash; got != want {
			t.Errorf("%s: %s still pictures the bytes it had before", what, rel)
		}
	}

	t.Run("overwritten by an upload", func(t *testing.T) {
		rel := pictured(t, "overwrite.webm", "av1-opus.webm", av1)
		j.upload(t, dir, "?overwrite=true", part{"files", "overwrite.webm", fixture(t, "vp8-vorbis.webm")})
		expect(t, "an overwriting upload", rel, "vp8-vorbis.webm", vp8)
	})

	t.Run("replaced through a resumable session", func(t *testing.T) {
		rel := pictured(t, "session.webm", "av1-opus.webm", av1)
		j.resumable(t, dir, "session.webm", fixture(t, "vp8-vorbis.webm"), 8192, true)
		expect(t, "a resumable replace", rel, "vp8-vorbis.webm", vp8)
	})

	t.Run("replaced by a backup that keeps the old date", func(t *testing.T) {
		// Phone backup uploads a file and then sets its modified time to
		// when it was taken (#3973), which is older than any thumbnail.
		rel := pictured(t, "backup.webm", "av1-opus.webm", av1)
		j.upload(t, dir, "?overwrite=true", part{"files", "backup.webm", fixture(t, "vp8-vorbis.webm")})
		w := j.json(t, http.MethodPut, "/api/v0/files/modified-time", j.admin, map[string]any{
			"filePath": rel, "modifiedAt": time.Now().Add(-365 * 24 * time.Hour).UTC().Format(time.RFC3339),
		})
		if w.Code != http.StatusOK && w.Code != http.StatusNoContent {
			t.Fatalf("set modified time = %d: %s", w.Code, w.Body.String())
		}
		expect(t, "a backup with an old date", rel, "vp8-vorbis.webm", vp8)
	})

	t.Run("another file moved onto its path", func(t *testing.T) {
		// The file moved in was written before the thumbnail was cached, and
		// a move keeps its modified time.
		other := pictured(t, "older.webm", "vp8-vorbis.webm", vp8)
		rel := pictured(t, "moved-onto.webm", "av1-opus.webm", av1)
		w := j.json(t, http.MethodPut, "/api/v0/files", j.admin, map[string]any{"oldFilePath": other, "newFilePath": rel})
		if w.Code != http.StatusAccepted && w.Code != http.StatusOK {
			t.Fatalf("move = %d: %s", w.Code, w.Body.String())
		}
		j.waitFor(t, "the move", func() bool { return j.onDisk(t, other) == "" })
		expect(t, "a move onto the path", rel, "vp8-vorbis.webm", vp8)
	})

	t.Run("renamed away and another made in its place", func(t *testing.T) {
		rel := pictured(t, "renamed.webm", "av1-opus.webm", av1)
		moved := dir + "/renamed-away.webm"
		w := j.json(t, http.MethodPut, "/api/v0/files", j.admin, map[string]any{"oldFilePath": rel, "newFilePath": moved})
		if w.Code != http.StatusAccepted && w.Code != http.StatusOK {
			t.Fatalf("rename = %d: %s", w.Code, w.Body.String())
		}
		j.waitFor(t, "the rename", func() bool { return j.onDisk(t, moved) != "" })
		expect(t, "the renamed file", moved, "av1-opus.webm", av1)
		j.upload(t, dir, "", part{"files", "renamed.webm", fixture(t, "vp8-vorbis.webm")})
		expect(t, "a new file at the old name", rel, "vp8-vorbis.webm", vp8)
	})

	t.Run("deleted and made again", func(t *testing.T) {
		rel := pictured(t, "deleted.webm", "av1-opus.webm", av1)
		w := j.do(http.MethodDelete, "/api/v0/files?filePaths="+url.QueryEscape(rel), j.admin, nil, "", nil)
		if w.Code != http.StatusOK {
			t.Fatalf("delete = %d: %s", w.Code, w.Body.String())
		}
		j.waitFor(t, "the delete", func() bool { return j.onDisk(t, rel) == "" })
		if got := j.thumbnail(t, rel, "lg"); got.code != http.StatusNotFound {
			t.Errorf("a deleted file's thumbnail = %d, want 404", got.code)
		}
		j.upload(t, dir, "", part{"files", "deleted.webm", fixture(t, "vp8-vorbis.webm")})
		expect(t, "a file made again", rel, "vp8-vorbis.webm", vp8)
	})

	t.Run("a client thumbnail outlived by its file", func(t *testing.T) {
		// A client pictured an H.264 file; the file is then replaced by
		// another the device cannot picture either. The old picture must not
		// stand in for the new file: the client is asked again.
		j.upload(t, dir, "", part{"files", "client.mp4", fixture(t, "h264-gop12.mp4")})
		rel := dir + "/client.mp4"
		j.clientRenderReason(t, rel)
		j.putThumbnail(t, rel, solidJPEG(t, red))
		centerIs(t, "the client's thumbnail", j.jpegThumb(t, rel, "lg", 400), red)
		other := dir + "/client-older.mp4"
		j.upload(t, dir, "", part{"files", "client-older.mp4", fixture(t, "rotate-90.mp4")})
		// The other file was written before the picture, as a file moved in
		// from a backup would be.
		old := time.Now().Add(-time.Hour)
		if err := os.Chtimes(filepath.Join(j.filesDir, filepath.FromSlash(other)), old, old); err != nil {
			t.Fatal(err)
		}
		w := j.json(t, http.MethodPut, "/api/v0/files", j.admin, map[string]any{"oldFilePath": other, "newFilePath": rel})
		if w.Code != http.StatusAccepted && w.Code != http.StatusOK {
			t.Fatalf("move = %d: %s", w.Code, w.Body.String())
		}
		j.waitFor(t, "the move", func() bool { return j.onDisk(t, other) == "" })
		j.metadata(t, rel, "rotate-90.mp4")
		if reason := j.clientRenderReason(t, rel); reason != "unsupported" {
			t.Errorf("reason = %q, want unsupported", reason)
		}
	})

	t.Run("the cache cleared", func(t *testing.T) {
		rel := pictured(t, "cleared.webm", "av1-opus.webm", av1)
		if err := os.RemoveAll(j.cacheDir); err != nil {
			t.Fatal(err)
		}
		if err := os.MkdirAll(j.cacheDir, 0o755); err != nil {
			t.Fatal(err)
		}
		expect(t, "a cleared cache", rel, "av1-opus.webm", av1)
	})

	t.Run("a clip's thumbnail is its own", func(t *testing.T) {
		rel := pictured(t, "source.webm", "av1-opus.webm", av1)
		_, clip := j.trim(t, rel, 100, 1500)
		clipThumb := j.jpegThumb(t, clip, "lg", 400).hash
		j.upload(t, dir, "?overwrite=true", part{"files", "source.webm", fixture(t, "vp8-vorbis.webm")})
		expect(t, "the replaced source", rel, "vp8-vorbis.webm", vp8)
		if got := j.jpegThumb(t, clip, "lg", 400).hash; got != clipThumb {
			t.Error("replacing the source changed its clip's thumbnail")
		}
	})
}

// waitFor polls done until it holds, for a change a 202 left in flight.
func (j *journey) waitFor(t *testing.T, what string, done func() bool) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !done() {
		if time.Now().After(deadline) {
			t.Fatalf("%s never finished", what)
		}
		time.Sleep(10 * time.Millisecond)
	}
}
