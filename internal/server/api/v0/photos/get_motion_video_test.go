// cspell:words MVIMG xmpmeta

package v0_photos_test

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_photos "github.com/autobutler-org/quark/internal/server/api/v0/photos"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/ctxutil"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/gin-gonic/gin"
)

// TestMotionVideo_MetadataAndRangedPlayback: a motion photo's metadata
// describes its embedded video, GET /photos/motion-video plays exactly those
// bytes and honors a Range, and a plain still or a photo whose video was
// removed answers 404 while its metadata still loads (#3502).
func TestMotionVideo_MetadataAndRangedPlayback(t *testing.T) {
	clip, err := os.ReadFile("../../../../../pkg/util/videoutil/testdata/h264-gop12.mp4")
	if err != nil {
		t.Fatal(err)
	}
	// A JPEG in the older Android layout: the XMP gives the video's distance
	// from the end of the file.
	xmp := "http://ns.adobe.com/xap/1.0/\x00" +
		fmt.Sprintf(`<x:xmpmeta><rdf:Description GCamera:MicroVideo="1" GCamera:MicroVideoOffset="%d"/></x:xmpmeta>`, len(clip))
	still := append([]byte{0xFF, 0xD8, 0xFF, 0xE1, byte((len(xmp) + 2) >> 8), byte(len(xmp) + 2)}, xmp...)
	still = append(still, 0xFF, 0xDA, 0, 2, 1, 2, 3, 0xFF, 0xD9)
	motion := append(append([]byte{}, still...), clip...)

	reg := vfs.NewRegistry()
	mem := vfs.NewMemVFS("files")
	if err := reg.Register(vfs.Namespace{ID: "files", Description: "files"}, mem); err != nil {
		t.Fatal(err)
	}
	deps := deputil.NewDependencies().WithVFSRegistry(reg).WithDatabase(dbtest.NewDB(t))
	gin.SetMode(gin.TestMode)
	engine := gin.New()
	engine.Use(func(c *gin.Context) {
		c = ctxutil.With(c, "deps", deps)
		c = ctxutil.With(c, "principal", accessutil.System)
		c.Next()
	})
	serverutil.RegisterRouterWithGroup(engine.Group("/api/v0"), v0_photos.NewRouter())
	for name, data := range map[string][]byte{"MVIMG_1.jpg": motion, "shared.jpg": still, "plain.jpg": still[len(xmp)+6:]} {
		if err := mem.Write(context.Background(), "/"+name, bytes.NewReader(data), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatal(err)
		}
	}

	get := func(route, name, byteRange string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, "/api/v0/photos/"+route+"?relPath="+url.QueryEscape(name), nil)
		if byteRange != "" {
			req.Header.Set("Range", byteRange)
		}
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		return w
	}
	motionVideo := func(name string) *photoutil.MotionVideoInfo {
		t.Helper()
		w := get("metadata", name, "")
		if w.Code != http.StatusOK {
			t.Fatalf("metadata of %s returned %d: %s", name, w.Code, w.Body.String())
		}
		var body v0_photos.PhotoMetadataJSON
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
			t.Fatal(err)
		}
		return body.MotionVideo
	}

	if info := motionVideo("MVIMG_1.jpg"); info == nil || info.Size != int64(len(clip)) || info.Reason != "" || info.VideoCodec != "h264" {
		t.Fatalf("motion photo's metadata = %+v", info)
	}
	if info := motionVideo("shared.jpg"); info == nil || info.Reason != photoutil.MotionVideoMissing {
		t.Fatalf("metadata of a photo whose video was removed = %+v, want reason missing", info)
	}
	if info := motionVideo("plain.jpg"); info != nil {
		t.Fatalf("a plain still reports a video: %+v", info)
	}

	w := get("motion-video", "MVIMG_1.jpg", "")
	if w.Code != http.StatusOK || !bytes.Equal(w.Body.Bytes(), clip) || w.Header().Get("Content-Type") != "video/mp4" {
		t.Fatalf("playback returned %d, %d bytes of %q", w.Code, w.Body.Len(), w.Header().Get("Content-Type"))
	}
	w = get("motion-video", "MVIMG_1.jpg", "bytes=100-199")
	wantRange := fmt.Sprintf("bytes 100-199/%d", len(clip))
	if w.Code != http.StatusPartialContent || !bytes.Equal(w.Body.Bytes(), clip[100:200]) || w.Header().Get("Content-Range") != wantRange {
		t.Fatalf("ranged playback returned %d, Content-Range %q, want 206 and %q", w.Code, w.Header().Get("Content-Range"), wantRange)
	}
	for _, name := range []string{"shared.jpg", "plain.jpg", "gone.jpg"} {
		if w := get("motion-video", name, ""); w.Code != http.StatusNotFound {
			t.Fatalf("playback of %s returned %d, want 404", name, w.Code)
		}
	}
	if w := get("motion-video", "", ""); w.Code != http.StatusBadRequest {
		t.Fatalf("playback without relPath returned %d, want 400", w.Code)
	}
}
