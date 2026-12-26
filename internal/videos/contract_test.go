package videos_test

// cspell:ignore prores faststart

import (
	"encoding/json"
	"fmt"
	"math"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/videos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/jobutil"
)

// These tests pin the HTTP contract of /api/v1/videos over sprocket's corpus
// (#3412): the status codes, the JSON field names and units, and the error
// mapping are Quark's, and sprocket only returns typed errors and a probe
// result. A sprocket bump that changes any of them fails here, by field.
//
// Every fixture in testdata that sprocket ships is a copy of a file in its
// testdata/corpus at the version go.mod pins, and the metadata each row
// expects is that file's golden JSON in Quark's units: duration rounded to
// three decimals, ffprobe's codec names, and ffprobe's counterclockwise
// rotation, so sprocket's rotate-90.mp4 reports 270. The corpus has no
// variable-framerate or multi-audio file, so neither is covered here.

// contractVideo is one corpus file and what each route answers about it.
type contractVideo struct {
	file string
	// The metadata fields that come from the probe.
	duration   float64
	videoCodec string
	audioCodec string
	bitrate    int64
	rotation   int
	// formats is what GET /videos/transcode/formats lists for it.
	formats []string
	// trimReason is the reason a trim's 422 names, or "" when it trims.
	trimReason string
}

// mp4Targets is what an H.264 and AAC file in the MP4 family converts to.
var mp4Targets = []string{"mov", "mkv", "m4v", "3gp", "3g2", "ts"}

// mkvTargets is what Matroska converts to: the MP4 family, never TS.
var mkvTargets = []string{"mp4", "mov", "m4v", "3gp", "3g2"}

// tsTargets is what a transport stream converts to: never Matroska.
var tsTargets = []string{"mp4", "mov", "m4v", "3gp", "3g2"}

var contractVideos = []contractVideo{
	{file: "h264-aac.mp4", duration: 2, videoCodec: "h264", audioCodec: "aac", bitrate: 75520, formats: mp4Targets},
	{file: "h264-aac-faststart.mp4", duration: 2, videoCodec: "h264", audioCodec: "aac", bitrate: 75520, formats: mp4Targets},
	{file: "h264-gop12.mp4", duration: 3, videoCodec: "h264", audioCodec: "aac", bitrate: 82522, formats: mp4Targets},
	{file: "h264-gop72.mp4", duration: 4, videoCodec: "h264", audioCodec: "aac", bitrate: 72214, formats: mp4Targets},
	{file: "rotate-90.mp4", duration: 2, videoCodec: "h264", audioCodec: "aac", bitrate: 75520, rotation: 270, formats: mp4Targets},
	{file: "rotate-180.mp4", duration: 2, videoCodec: "h264", audioCodec: "aac", bitrate: 75520, rotation: 180, formats: mp4Targets},
	{file: "rotate-270.mp4", duration: 2, videoCodec: "h264", audioCodec: "aac", bitrate: 75520, rotation: 90, formats: mp4Targets},
	{file: "no-audio.mp4", duration: 2, videoCodec: "h264", bitrate: 37216, formats: mp4Targets},
	{file: "fragmented.mp4", duration: 2.083, videoCodec: "h264", audioCodec: "aac", bitrate: 72161, formats: []string{}, trimReason: "fragmented"},
	{file: "hevc-aac-8bit.mov", duration: 2, videoCodec: "hevc", audioCodec: "aac", bitrate: 76460, formats: []string{"mp4", "mkv", "m4v", "3gp", "3g2", "ts"}},
	{file: "hevc-aac-10bit.mov", duration: 2, videoCodec: "hevc", audioCodec: "aac", bitrate: 76612, formats: []string{"mp4", "mkv", "m4v", "3gp", "3g2", "ts"}},
	{file: "prores-pcm.mov", duration: 0.25, videoCodec: "prores", audioCodec: "pcm_s16le", bitrate: 1132640, formats: []string{}},
	{file: "h264-aac.mkv", duration: 2.021, videoCodec: "h264", audioCodec: "aac", bitrate: 70103, formats: mkvTargets},
	{file: "hevc-aac-copy.mkv", duration: 2.021, videoCodec: "hevc", audioCodec: "aac", bitrate: 70282, formats: mkvTargets},
	{file: "vp8-vorbis.webm", duration: 2.021, videoCodec: "vp8", audioCodec: "vorbis", bitrate: 153365, formats: []string{"mkv"}},
	{file: "vp9-opus.webm", duration: 2.008, videoCodec: "vp9", audioCodec: "opus", bitrate: 127318, formats: []string{"mp4", "mov", "mkv"}},
	{file: "av1-opus.webm", duration: 2.008, videoCodec: "av1", audioCodec: "opus", bitrate: 98151, formats: []string{"mp4", "mov", "mkv"}},
	{file: "h264-aac.ts", duration: 2.021, videoCodec: "h264", audioCodec: "aac", bitrate: 116817, formats: tsTargets, trimReason: "cannot_trim"},
	{file: "hevc-aac.ts", duration: 2.021, videoCodec: "hevc", audioCodec: "aac", bitrate: 124258, formats: tsTargets, trimReason: "cannot_trim"},
	// An M2TS file's own format is not TS, so plain TS is offered.
	{file: "h264-aac.m2ts", duration: 2.021, videoCodec: "h264", audioCodec: "aac", bitrate: 121583, formats: append(slices.Clone(tsTargets), "ts"), trimReason: "cannot_trim"},
}

// contractDir is where each test puts its videos, one folder down so the
// folder listing a trim must leave alone holds nothing else.
const contractDir = "contract"

// put copies the fixture named file into contractDir and returns its relPath.
func (h harness) put(t *testing.T, file string) string {
	t.Helper()
	rel := path.Join(contractDir, file)
	copyFixture(t, filepath.Join("testdata", file), filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	return rel
}

// putBytes writes b as rel and returns rel.
func (h harness) putBytes(t *testing.T, rel string, b []byte) string {
	t.Helper()
	p := filepath.Join(h.filesDir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p, b, 0o644); err != nil {
		t.Fatal(err)
	}
	return rel
}

// listing is the names in the folder rel, for checking a failed edit wrote
// nothing beside it.
func (h harness) listing(t *testing.T, rel string) []string {
	t.Helper()
	entries, err := os.ReadDir(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
	if err != nil {
		t.Fatal(err)
	}
	names := make([]string, 0, len(entries))
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names
}

// jsonBody decodes a response body as generic JSON, so a comparison sees
// every field the wire carries, extra and missing ones included.
func jsonBody(t *testing.T, body []byte) map[string]any {
	t.Helper()
	var out map[string]any
	if err := json.Unmarshal(body, &out); err != nil {
		t.Fatalf("body %s is not a JSON object: %v", body, err)
	}
	return out
}

// diffFields reports every field where got and want differ, by name.
func diffFields(t *testing.T, what string, got, want map[string]any) {
	t.Helper()
	keys := map[string]bool{}
	for k := range got {
		keys[k] = true
	}
	for k := range want {
		keys[k] = true
	}
	for _, k := range slices.Sorted(func(yield func(string) bool) {
		for k := range keys {
			if !yield(k) {
				return
			}
		}
	}) {
		g, gok := got[k]
		w, wok := want[k]
		switch {
		case !gok:
			t.Errorf("%s: field %q missing, want %v", what, k, w)
		case !wok:
			t.Errorf("%s: unexpected field %q = %v", what, k, g)
		case !reflect.DeepEqual(g, w):
			t.Errorf("%s: field %q = %v, want %v", what, k, g, w)
		}
	}
}

// errorBody checks a response is code with a body of exactly the error, so
// no partial metadata rides along with it.
func errorBody(t *testing.T, what string, code, wantCode int, body []byte) {
	t.Helper()
	if code != wantCode {
		t.Fatalf("%s = %d, want %d: %s", what, code, wantCode, body)
	}
	got := jsonBody(t, body)
	if msg, _ := got["error"].(string); msg == "" || len(got) != 1 {
		t.Errorf("%s body = %s, want only a non-empty error", what, body)
	}
}

// refusalBody checks a response is a 422 with a body of exactly the error and
// reason, naming reason.
func refusalBody(t *testing.T, what string, code int, body []byte, reason string) {
	t.Helper()
	if code != http.StatusUnprocessableEntity {
		t.Fatalf("%s = %d, want 422: %s", what, code, body)
	}
	got := jsonBody(t, body)
	if msg, _ := got["error"].(string); msg == "" || got["reason"] != reason || len(got) != 2 {
		t.Errorf("%s body = %s, want an error and reason %q, nothing else", what, body, reason)
	}
}

func TestContractMetadata(t *testing.T) {
	h := newHarness(t)
	for _, v := range contractVideos {
		t.Run(v.file, func(t *testing.T) {
			rel := h.put(t, v.file)
			stat, err := os.Stat(filepath.Join(h.filesDir, filepath.FromSlash(rel)))
			if err != nil {
				t.Fatal(err)
			}
			w := h.get("/api/v1/videos/metadata?relPath=" + rel + "&serial=" + testSerial)
			if w.Code != http.StatusOK {
				t.Fatalf("metadata = %d, want 200: %s", w.Code, w.Body.String())
			}
			want := map[string]any{
				"fileName":   v.file,
				"fileSize":   float64(stat.Size()),
				"mtime":      float64(stat.ModTime().Unix()),
				"duration":   v.duration,
				"width":      float64(128),
				"height":     float64(72),
				"videoCodec": v.videoCodec,
				"bitrate":    float64(v.bitrate),
				"framerate":  float64(24),
				"rotation":   float64(v.rotation),
				"isFavorite": false,
				"albums":     []any{},
			}
			// audioCodec is omitted, not empty, for a video with no sound.
			if v.audioCodec != "" {
				want["audioCodec"] = v.audioCodec
			}
			diffFields(t, "metadata", jsonBody(t, w.Body.Bytes()), want)
		})
	}
}

// truncatedMP4 is h264-aac.mp4, whose moov is at the end, with the end cut
// off: the moov is gone.
func truncatedMP4(t *testing.T) []byte {
	t.Helper()
	clip, err := os.ReadFile("testdata/h264-aac.mp4")
	if err != nil {
		t.Fatal(err)
	}
	return clip[:len(clip)-512]
}

func TestContractMetadataErrors(t *testing.T) {
	h := newHarness(t)
	h.put(t, "h264-aac.mp4")
	h.put(t, "unsupported.avi")
	h.putBytes(t, path.Join(contractDir, "notes.mp4"), []byte("this is a text file, not a video\n"))
	h.putBytes(t, path.Join(contractDir, "cut.mp4"), truncatedMP4(t))
	if err := os.MkdirAll(filepath.Join(h.filesDir, contractDir, "folder.mp4"), 0o755); err != nil {
		t.Fatal(err)
	}
	metadata := func(query string) (int, []byte) {
		w := h.get("/api/v1/videos/metadata" + query)
		return w.Code, w.Body.Bytes()
	}
	of := func(name string) string {
		return "?relPath=" + contractDir + "/" + name + "&serial=" + testSerial
	}

	errorCases := []struct {
		name, query string
		want        int
	}{
		{"missing relPath", "?serial=" + testSerial, http.StatusBadRequest},
		{"empty relPath", "?relPath=&serial=" + testSerial, http.StatusBadRequest},
		{"a file that is not there", of("gone.mp4"), http.StatusNotFound},
		{"a folder", of("folder.mp4"), http.StatusNotFound},
		{"a device that is not attached", "?relPath=" + contractDir + "/h264-aac.mp4&serial=nope", http.StatusNotFound},
	}
	for _, c := range errorCases {
		t.Run(c.name, func(t *testing.T) {
			code, body := metadata(c.query)
			errorBody(t, "metadata", code, c.want, body)
		})
	}

	refusals := []struct {
		name, file, reason string
	}{
		{"text saved as .mp4", "notes.mp4", "unsupported_format"},
		{"an MP4 cut off before its moov", "cut.mp4", "damaged"},
		{"an AVI", "unsupported.avi", "unsupported_format"},
	}
	for _, c := range refusals {
		t.Run(c.name, func(t *testing.T) {
			code, body := metadata(of(c.file))
			refusalBody(t, "metadata", code, body, c.reason)
		})
	}

	t.Run("no access", func(t *testing.T) {
		*h.principal = accessutil.Principal{UserID: h.user(t, "eve")}
		t.Cleanup(func() { *h.principal = accessutil.System })
		for _, name := range []string{"h264-aac.mp4", "gone.mp4", "notes.mp4"} {
			code, body := metadata(of(name))
			errorBody(t, "metadata of "+name+" without access", code, http.StatusNotFound, body)
		}
	})
}

// formatsOf is the formats GET /videos/transcode/formats answers query with,
// each checked to carry its format, its label, and only the documented
// optional drop-disclosure fields when converting drops content.
func (h harness) formatsOf(t *testing.T, query string) []string {
	t.Helper()
	w := h.get("/api/v1/videos/transcode/formats" + query)
	if w.Code != http.StatusOK {
		t.Fatalf("formats = %d, want 200: %s", w.Code, w.Body.String())
	}
	var body map[string][]map[string]any
	if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil || len(body) != 1 || body["formats"] == nil {
		t.Fatalf("formats body %s is not {formats: [...]}: %v", w.Body.String(), err)
	}
	allowedKeys := map[string]bool{
		"format":      true,
		"label":       true,
		"drops":       true,
		"keeps":       true,
		"dropWarning": true,
		"keptSummary": true,
	}
	got := []string{}
	for _, f := range body["formats"] {
		format, _ := f["format"].(string)
		want := videos.Format(format).Label()
		if want == "" || f["label"] != want {
			t.Errorf("format entry %v, want format and its label %q", f, want)
		}
		for k := range f {
			if !allowedKeys[k] {
				t.Errorf("format entry %v has unexpected key %q", f, k)
			}
		}
		if len(f) > 2 {
			if _, hasDrops := f["drops"]; !hasDrops {
				t.Errorf("format entry %v has extra fields without drops", f)
			}
			if _, hasWarning := f["dropWarning"]; !hasWarning {
				t.Errorf("format entry %v has extra fields without dropWarning", f)
			}
		}
		got = append(got, format)
	}
	return got
}

func TestContractTranscodeFormats(t *testing.T) {
	h := newHarness(t)
	t.Run("every format the device writes", func(t *testing.T) {
		if got, want := h.formatsOf(t, ""), []string{"mp4", "mov", "mkv", "webm", "m4v", "3gp", "3g2", "ts"}; !slices.Equal(got, want) {
			t.Errorf("formats = %v, want %v", got, want)
		}
	})
	for _, v := range contractVideos {
		t.Run(v.file, func(t *testing.T) {
			rel := h.put(t, v.file)
			got := h.formatsOf(t, "?relPath="+rel+"&serial="+testSerial)
			if !slices.Equal(got, v.formats) {
				t.Errorf("formats = %v, want %v", got, v.formats)
			}
			if own := strings.TrimPrefix(path.Ext(v.file), "."); slices.Contains(got, own) {
				t.Errorf("formats %v offer the video's own format %s", got, own)
			}
		})
	}
	h.put(t, "unsupported.avi")
	h.putBytes(t, path.Join(contractDir, "cut.mp4"), truncatedMP4(t))
	for _, c := range []struct{ file, reason string }{
		{"unsupported.avi", "unsupported_format"},
		{"cut.mp4", "damaged"},
	} {
		t.Run(c.file, func(t *testing.T) {
			w := h.get("/api/v1/videos/transcode/formats?relPath=" + contractDir + "/" + c.file + "&serial=" + testSerial)
			refusalBody(t, "formats", w.Code, w.Body.Bytes(), c.reason)
		})
	}
	t.Run("a file that is not there", func(t *testing.T) {
		w := h.get("/api/v1/videos/transcode/formats?relPath=" + contractDir + "/gone.mp4&serial=" + testSerial)
		errorBody(t, "formats", w.Code, http.StatusNotFound, w.Body.Bytes())
	})
	t.Run("path traversal", func(t *testing.T) {
		w := h.get("/api/v1/videos/transcode/formats?relPath=../../../../etc/passwd&serial=" + testSerial)
		errorBody(t, "formats", w.Code, http.StatusBadRequest, w.Body.Bytes())
	})
}

// TestContractTranscodeMatchesFormats posts every format the device writes
// for every corpus video: the ones the formats route lists queue a job and
// every other one is a 400, so the list and the route never disagree.
func TestContractTranscodeMatchesFormats(t *testing.T) {
	h := newHarness(t)
	queued := 0
	for _, v := range contractVideos {
		t.Run(v.file, func(t *testing.T) {
			rel := h.put(t, v.file)
			for _, f := range videos.Formats() {
				format := string(f)
				w := h.post(transcodeBody(rel, format, "original"))
				if slices.Contains(v.formats, format) {
					acceptedJobID(t, w)
					if body := jsonBody(t, w.Body.Bytes()); len(body) != 1 {
						t.Errorf("transcode to %s body = %s, want only jobId", format, w.Body.String())
					}
					queued++
					continue
				}
				errorBody(t, "transcode to "+format, w.Code, http.StatusBadRequest, w.Body.Bytes())
			}
		})
	}
	if ids := h.listedJobIDs(t); len(ids) != queued {
		t.Errorf("GET /jobs lists %d jobs, want the %d queued", len(ids), queued)
	}
}

func TestContractTranscodeRejects(t *testing.T) {
	h := newHarness(t)
	mp4 := h.put(t, "h264-aac.mp4")
	webm := h.put(t, "vp8-vorbis.webm")
	h.put(t, "unsupported.avi")
	h.putBytes(t, path.Join(contractDir, "notes.mp4"), []byte("this is a text file, not a video\n"))
	h.putBytes(t, path.Join(contractDir, "cut.mp4"), truncatedMP4(t))
	cases := []struct {
		name, body string
		want       int
	}{
		{"small quality", transcodeBody(mp4, "mkv", "small"), http.StatusBadRequest},
		{"an unknown quality", transcodeBody(mp4, "mkv", "best"), http.StatusBadRequest},
		{"its own format", transcodeBody(mp4, "mp4", "original"), http.StatusBadRequest},
		{"its own format in another case", transcodeBody(webm, "WEBM", "original"), http.StatusBadRequest},
		{"avi, which the device does not write", transcodeBody(mp4, "avi", "original"), http.StatusBadRequest},
		{"h264 into webm", transcodeBody(mp4, "webm", "original"), http.StatusBadRequest},
		{"vp8 into mp4", transcodeBody(webm, "mp4", "original"), http.StatusBadRequest},
		{"a missing source", transcodeBody(contractDir+"/gone.mp4", "mkv", "original"), http.StatusNotFound},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			w := h.post(c.body)
			errorBody(t, "transcode", w.Code, c.want, w.Body.Bytes())
		})
	}
	for _, c := range []struct{ name, file, format, reason string }{
		{"an avi source", "unsupported.avi", "mp4", "unsupported_format"},
		{"text saved as .mp4", "notes.mp4", "mkv", "unsupported_format"},
		{"an MP4 cut off before its moov", "cut.mp4", "mkv", "damaged"},
	} {
		t.Run(c.name, func(t *testing.T) {
			w := h.post(transcodeBody(contractDir+"/"+c.file, c.format, "original"))
			refusalBody(t, "transcode", w.Code, w.Body.Bytes(), c.reason)
		})
	}
	if ids := h.listedJobIDs(t); len(ids) != 0 {
		t.Errorf("refused transcodes queued jobs %v", ids)
	}
}

// TestContractTranscodeOutputReprobes runs one conversion out of each source
// container family to the end and reads the output back through GET
// /videos/metadata: the same streams, dimensions, and framerate, and the same
// duration to within a frame.
func TestContractTranscodeOutputReprobes(t *testing.T) {
	cases := []struct{ file, format string }{
		{"rotate-90.mp4", "mov"},
		{"hevc-aac-8bit.mov", "mp4"},
		{"hevc-aac-copy.mkv", "mov"},
		{"h264-aac.mkv", "mp4"},
		{"vp8-vorbis.webm", "mkv"},
		{"av1-opus.webm", "mp4"},
		{"h264-aac.m2ts", "mp4"},
	}
	for _, c := range cases {
		t.Run(c.file+" to "+c.format, func(t *testing.T) {
			h := newHarness(t)
			h.runWorker(t)
			rel := h.put(t, c.file)
			before := h.hash(t, rel)
			src := h.metadata(t, rel)

			id := acceptedJobID(t, h.post(transcodeBody(rel, c.format, "original")))
			h.waitForStatus(t, id, jobutil.StatusCompleted)
			out := h.metadata(t, strings.TrimSuffix(rel, path.Ext(rel))+"."+c.format)
			if out.VideoCodec != src.VideoCodec || out.AudioCodec != src.AudioCodec ||
				out.Width != src.Width || out.Height != src.Height || out.Framerate != src.Framerate ||
				math.Abs(out.Duration-src.Duration) > 1/src.Framerate {
				t.Errorf("output reads as %+v, want the source's streams %+v", out, src)
			}
			// MOV and MP4 carry the display matrix; Matroska does not.
			if c.format != "mkv" && out.Rotation != src.Rotation {
				t.Errorf("output rotation = %d, want the source's %d", out.Rotation, src.Rotation)
			}
			if h.hash(t, rel) != before {
				t.Error("the conversion changed the source")
			}
		})
	}
}

// trimBody is a POST /videos/trim body for rel on the test disk.
func trimBody(rel string, startMs, endMs int64) string {
	return fmt.Sprintf(`{"relPath":%q,"serial":%q,"startMs":%d,"endMs":%d}`, rel, testSerial, startMs, endMs)
}

// TestContractTrim cuts every corpus video mid-GOP. One that trims answers
// exactly {jobId}, and its job completes with the detail exactly {relPath,
// actualStartMs} with the start asked for, naming a new clip of the same
// streams and leaving the source as it was (#3426); one that cannot answers
// a 422 naming why, queues nothing and writes nothing.
func TestContractTrim(t *testing.T) {
	h := newHarness(t)
	h.runWorker(t)
	for _, v := range contractVideos {
		t.Run(v.file, func(t *testing.T) {
			rel := h.put(t, v.file)
			before := h.hash(t, rel)
			listed := h.listing(t, contractDir)
			// A tenth of a second in is past the first keyframe and short
			// of the next in every file, prores-pcm.mov's quarter second too.
			startMs, endMs := int64(100), int64(math.Min(v.duration*1000, 1500)-50)

			w := h.trim(trimBody(rel, startMs, endMs))
			if v.trimReason != "" {
				refusalBody(t, "trim", w.Code, w.Body.Bytes(), v.trimReason)
				if got := h.listing(t, contractDir); !slices.Equal(got, listed) {
					t.Errorf("a refused trim left %v, want %v", got, listed)
				}
				return
			}
			if w.Code != http.StatusAccepted {
				t.Fatalf("trim = %d, want 202: %s", w.Code, w.Body.String())
			}
			queued := jsonBody(t, w.Body.Bytes())
			id, _ := queued["jobId"].(float64)
			diffFields(t, "trim", queued, map[string]any{"jobId": id})
			job := h.waitForStatus(t, int64(id), jobutil.StatusCompleted)
			ext := path.Ext(v.file)
			if !videos.Format(strings.TrimPrefix(ext, ".")).Valid() {
				ext = ".mp4"
			}
			clip := strings.TrimSuffix(rel, path.Ext(rel)) + "_trimmed" + ext
			diffFields(t, "trim job detail", jsonBody(t, job.Detail), map[string]any{
				"relPath":       clip,
				"actualStartMs": float64(startMs),
			})

			src, out := h.metadata(t, rel), h.metadata(t, clip)
			if out.VideoCodec != src.VideoCodec || out.AudioCodec != src.AudioCodec ||
				out.Width != src.Width || out.Height != src.Height || out.Rotation != src.Rotation {
				t.Errorf("clip reads as %+v, want the source's streams %+v", out, src)
			}
			if want := float64(endMs-startMs) / 1000; math.Abs(out.Duration-want) > 2/src.Framerate {
				t.Errorf("clip duration = %v, want %v", out.Duration, want)
			}
			if h.hash(t, rel) != before {
				t.Error("the trim changed the source")
			}
		})
	}
}

func TestContractTrimRejects(t *testing.T) {
	h := newHarness(t)
	rel := h.put(t, "h264-gop12.mp4") // three seconds
	notes := h.putBytes(t, path.Join(contractDir, "notes.mp4"), []byte("this is a text file, not a video\n"))
	cut := h.putBytes(t, path.Join(contractDir, "cut.mp4"), truncatedMP4(t))
	h.put(t, "unsupported.avi")
	if err := os.MkdirAll(filepath.Join(h.filesDir, contractDir, "folder.mp4"), 0o755); err != nil {
		t.Fatal(err)
	}
	listed := h.listing(t, contractDir)

	cases := []struct {
		name, body string
		want       int
	}{
		{"a start at the end", trimBody(rel, 3000, 3500), http.StatusBadRequest},
		{"a start past the end", trimBody(rel, 5000, 6000), http.StatusBadRequest},
		{"an end before the start", trimBody(rel, 1000, 500), http.StatusBadRequest},
		{"an end at the start", trimBody(rel, 1000, 1000), http.StatusBadRequest},
		{"a negative start", trimBody(rel, -100, 500), http.StatusBadRequest},
		{"no relPath", trimBody("", 0, 500), http.StatusBadRequest},
		{"a malformed body", `{`, http.StatusBadRequest},
		{"a file that is not there", trimBody(contractDir+"/gone.mp4", 0, 500), http.StatusNotFound},
		{"a folder", trimBody(contractDir+"/folder.mp4", 0, 500), http.StatusNotFound},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			w := h.trim(c.body)
			errorBody(t, "trim", w.Code, c.want, w.Body.Bytes())
		})
	}
	for _, c := range []struct{ name, rel, reason string }{
		{"text saved as .mp4", notes, "unsupported_format"},
		{"an MP4 cut off before its moov", cut, "damaged"},
		{"an AVI", contractDir + "/unsupported.avi", "unsupported_format"},
	} {
		t.Run(c.name, func(t *testing.T) {
			w := h.trim(trimBody(c.rel, 0, 500))
			refusalBody(t, "trim", w.Code, w.Body.Bytes(), c.reason)
		})
	}
	if got := h.listing(t, contractDir); !slices.Equal(got, listed) {
		t.Errorf("refused trims left %v, want only %v", got, listed)
	}
}

// TestContractTrimClampsTheEnd asks for an end long past the video's: the
// clip runs from the start to the end of the video.
func TestContractTrimClampsTheEnd(t *testing.T) {
	h := newHarness(t)
	h.runWorker(t)
	rel := h.put(t, "h264-gop12.mp4")
	got := h.trimOK(t, rel, 1000, 99_000)
	if got.ActualStartMs != 1000 {
		t.Errorf("actualStartMs = %d, want 1000", got.ActualStartMs)
	}
	src, out := h.metadata(t, rel), h.metadata(t, got.RelPath)
	if want := src.Duration - 1; math.Abs(out.Duration-want) > 2/src.Framerate {
		t.Errorf("clip duration = %v, want %v", out.Duration, want)
	}
}

// TestContractTrimIsTheCallersClip trims as an account with write on the
// folder: the account owns the new clip, gains nothing on the source, and the
// source is byte for byte as it was.
func TestContractTrimIsTheCallersClip(t *testing.T) {
	h := newHarness(t)
	h.runWorker(t)
	rel := h.put(t, "h264-gop12.mp4")
	before := h.hash(t, rel)
	user := h.user(t, "carol")
	h.grant(t, user, contractDir, accessutil.Write)
	*h.principal = accessutil.Principal{UserID: user}

	got := h.trimOK(t, rel, 700, 1900)
	level := func(rel string) string {
		var level string
		_ = h.database.Db.QueryRow(`SELECT level FROM path_access WHERE rel_path = $1 AND user_id = $2`, rel, user).Scan(&level)
		return level
	}
	if l := level(got.RelPath); l != "owner" {
		t.Errorf("the caller's level on the clip %s = %q, want owner", got.RelPath, l)
	}
	if l := level(rel); l != "" {
		t.Errorf("the caller gained %q on the source, want nothing", l)
	}
	if h.hash(t, rel) != before {
		t.Error("the trim changed the source")
	}
}
