// cspell:words mpvd SEFH SEFT ftyp MVIMG xmpmeta

package photos_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// motionClip is a real MP4, the video a motion photo carries.
func motionClip(t *testing.T) []byte {
	t.Helper()
	clip, err := os.ReadFile("../videos/testdata/h264-gop12.mp4")
	if err != nil {
		t.Fatal(err)
	}
	return clip
}

// withXMP puts an XMP packet into a JPEG, in an APP1 segment straight after
// the start-of-image marker, where a camera writes it.
func withXMP(jpeg []byte, xmp string) []byte {
	payload := "http://ns.adobe.com/xap/1.0/\x00" + `<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF><rdf:Description ` + xmp + `</rdf:RDF></x:xmpmeta>`
	segment := []byte{0xFF, 0xE1, 0, 0}
	binary.BigEndian.PutUint16(segment[2:], uint16(len(payload)+2))
	out := append([]byte{}, jpeg[:2]...)
	out = append(out, segment...)
	out = append(out, payload...)
	return append(out, jpeg[2:]...)
}

// microVideoJPEG is a motion photo in the older Android layout: the XMP gives
// the video's distance from the end of the file.
func microVideoJPEG(still, clip []byte) []byte {
	xmp := fmt.Sprintf(`GCamera:MicroVideo="1" GCamera:MicroVideoVersion="1" GCamera:MicroVideoOffset="%d"/>`, len(clip))
	return append(withXMP(still, xmp), clip...)
}

// containerJPEG is a motion photo in the newer Android layout: the XMP lists
// the parts that follow the still, each with its length. trailing bytes of a
// further part follow the video.
func containerJPEG(still, clip, trailing []byte) []byte {
	xmp := fmt.Sprintf(`GCamera:MotionPhoto="1" GCamera:MotionPhotoVersion="1">`+
		`<Container:Directory><rdf:Seq>`+
		`<rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary" Item:Length="0" Item:Padding="0"/></rdf:li>`+
		`<rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="%d" Item:Padding="0"/></rdf:li>`,
		len(clip))
	if len(trailing) > 0 {
		xmp += fmt.Sprintf(`<rdf:li rdf:parseType="Resource"><Container:Item Item:Mime="image/jpeg" Item:Semantic="GainMap" Item:Length="%d"/></rdf:li>`, len(trailing))
	}
	xmp += `</rdf:Seq></Container:Directory></rdf:Description>`
	return append(append(withXMP(still, xmp), clip...), trailing...)
}

// box is one ISO BMFF box.
func box(kind string, payload []byte) []byte {
	out := make([]byte, 8, 8+len(payload))
	binary.BigEndian.PutUint32(out, uint32(8+len(payload)))
	copy(out[4:], kind)
	return append(out, payload...)
}

// motionHEIC is a motion photo in the Android HEIC layout: the video sits in
// a box of its own after the image's.
func motionHEIC(clip []byte) []byte {
	out := box("ftyp", []byte("heic\x00\x00\x00\x00mif1heic"))
	out = append(out, box("meta", make([]byte, 64))...)
	out = append(out, box("mdat", make([]byte, 256))...)
	return append(out, box("mpvd", clip)...)
}

// samsungTrailer appends the trailer a Samsung camera writes: each entry's
// data, then a directory of them, its length, and the closing tag.
func samsungTrailer(still, clip []byte) []byte {
	entry := func(kind uint16, name string, data []byte) []byte {
		out := make([]byte, 8)
		binary.LittleEndian.PutUint16(out[2:], kind)
		binary.LittleEndian.PutUint32(out[4:], uint32(len(name)))
		return append(append(out, name...), data...)
	}
	entries := [][]byte{
		entry(0x0a30, "MotionPhoto_Data", clip),
		entry(0x0a31, "MotionPhoto_Version", []byte("mpv2")),
	}
	kinds := []uint16{0x0a30, 0x0a31}
	out := append([]byte{}, still...)
	starts := make([]int, len(entries))
	for i, e := range entries {
		starts[i] = len(out)
		out = append(out, e...)
	}
	dirPos := len(out)
	dir := []byte("SEFH")
	dir = binary.LittleEndian.AppendUint32(dir, 106)
	dir = binary.LittleEndian.AppendUint32(dir, uint32(len(entries)))
	for i, e := range entries {
		dir = binary.LittleEndian.AppendUint16(dir, 0)
		dir = binary.LittleEndian.AppendUint16(dir, kinds[i])
		dir = binary.LittleEndian.AppendUint32(dir, uint32(dirPos-starts[i]))
		dir = binary.LittleEndian.AppendUint32(dir, uint32(len(e)))
	}
	out = append(out, dir...)
	out = binary.LittleEndian.AppendUint32(out, uint32(len(dir)))
	return append(out, "SEFT"...)
}

// TestFindMotionVideo: each layout a phone writes is found, exactly where the
// video's bytes are, and a photo without a video is left a plain still.
func TestFindMotionVideo(t *testing.T) {
	t.Parallel()
	clip := motionClip(t)
	still := photoJPEG(t, 1)
	stripped := microVideoJPEG(still, clip)
	stripped = stripped[:len(stripped)-len(clip)]
	cases := []struct {
		name    string
		file    string
		data    []byte
		want    bool
		wantErr error
	}{
		{name: "older Android JPEG, offset from the end", file: "MVIMG_1.jpg", data: microVideoJPEG(still, clip), want: true},
		{name: "newer Android JPEG, part lengths", file: "PXL_1.MP.jpg", data: containerJPEG(still, clip, nil), want: true},
		{name: "newer Android JPEG, a part after the video", file: "PXL_2.MP.jpg", data: containerJPEG(still, clip, bytes.Repeat([]byte{7}, 500)), want: true},
		{name: "Android HEIC, video box", file: "PXL_3.MP.heic", data: motionHEIC(clip), want: true},
		{name: "Samsung JPEG trailer", file: "20260101_1.jpg", data: samsungTrailer(still, clip), want: true},
		{name: "Samsung HEIC trailer", file: "20260101_2.heic", data: samsungTrailer(motionHEIC(nil)[:360], clip), want: true},
		{name: "plain JPEG", file: "plain.jpg", data: still},
		{name: "JPEG with other XMP", file: "edited.jpg", data: withXMP(still, `xmp:Rating="5"/>`)},
		{name: "video removed, note kept", file: "shared.jpg", data: stripped, wantErr: photos.ErrMotionVideoMissing},
		{name: "offset pointing at the still", file: "wrong.jpg", data: withXMP(still, `GCamera:MicroVideo="1" GCamera:MicroVideoOffset="40"/>`), wantErr: photos.ErrMotionVideoMissing},
		{name: "offset past the start of the file", file: "huge.jpg", data: withXMP(still, `GCamera:MicroVideo="1" GCamera:MicroVideoOffset="99999999999"/>`), wantErr: photos.ErrMotionVideoMissing},
		{name: "a PNG is never read", file: "shot.png", data: microVideoJPEG(still, clip)},
		{name: "empty file", file: "empty.jpg", data: nil},
		{name: "truncated trailer", file: "cut.jpg", data: append(append([]byte{}, still...), "\xff\xff\xff\x7fSEFT"...)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			video, err := photos.FindMotionVideo(bytes.NewReader(tc.data), int64(len(tc.data)), tc.file)
			if !errors.Is(err, tc.wantErr) {
				t.Fatalf("err = %v, want %v", err, tc.wantErr)
			}
			if !tc.want {
				if video != (photos.MotionVideo{}) {
					t.Fatalf("found %+v in a photo with no video", video)
				}
				return
			}
			if video.Length != int64(len(clip)) {
				t.Fatalf("length = %d, want %d", video.Length, len(clip))
			}
			got := tc.data[video.Offset : video.Offset+video.Length]
			if !bytes.Equal(got, clip) {
				t.Fatalf("the bytes at %d are not the video", video.Offset)
			}
		})
	}
}

// TestMotionPhoto_RecordedBadgedAndPlayed walks a motion photo through the
// library: the backfill records it without touching the file, the listing
// badges it and no plain still, its metadata describes the video, and the
// video opens as the exact bytes the phone embedded (#3502).
func TestMotionPhoto_RecordedBadgedAndPlayed(t *testing.T) {
	t.Parallel()
	clip := motionClip(t)
	motion := microVideoJPEG(photoJPEG(t, 1), clip)
	stripped := microVideoJPEG(photoJPEG(t, 2), clip)
	stripped = stripped[:len(stripped)-len(clip)]
	params := backfillLibrary(t, map[string][]byte{
		"trip/MVIMG_1.jpg": motion, "trip/plain.jpg": photoJPEG(t, 3), "trip/shared.jpg": stripped,
	})
	const serial = "USB-PHOTOS"
	if _, err := photos.BackfillHashes(params); err != nil {
		t.Fatal(err)
	}

	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	badged := func() map[string]bool {
		t.Helper()
		listing, err := photos.ListPhotos(photos.ListPhotosParams{
			Ctx: params.Ctx, Registry: params.Registry, Queries: params.Queries,
			Access: system.Access, Limit: math.MaxInt,
		})
		if err != nil {
			t.Fatal(err)
		}
		out := map[string]bool{}
		for _, photo := range listing.Photos {
			out[photo.RelPath] = photo.HasLiveVideo
		}
		return out
	}
	want := map[string]bool{"trip/MVIMG_1.jpg": true, "trip/plain.jpg": false, "trip/shared.jpg": false}
	if got := badged(); fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("badged = %v, want %v", got, want)
	}

	metadata := func(relPath string) *photos.MotionVideoInfo {
		t.Helper()
		result, err := photos.Metadata(photos.MetadataParams{
			Ctx: params.Ctx, Queries: params.Queries, Registry: params.Registry, Serial: serial, RelPath: relPath,
		})
		if err != nil {
			t.Fatal(err)
		}
		if len(result.SoftErrors) > 0 {
			t.Fatalf("soft errors for %s: %v", relPath, result.SoftErrors)
		}
		if result.Width == 0 {
			t.Fatalf("%s: the still was not read", relPath)
		}
		return result.MotionVideo
	}
	info := metadata("trip/MVIMG_1.jpg")
	if info == nil || info.Size != int64(len(clip)) || info.VideoCodec != "h264" || info.DurationMs <= 0 || info.Reason != "" {
		t.Fatalf("motion video = %+v", info)
	}
	if info := metadata("trip/plain.jpg"); info != nil {
		t.Fatalf("a plain still reports a video: %+v", info)
	}
	if info := metadata("trip/shared.jpg"); info == nil || info.Reason != photos.MotionVideoMissing {
		t.Fatalf("a photo whose video was removed = %+v, want reason missing", info)
	}

	opened, err := photos.OpenMotionVideo(photos.OpenMotionVideoParams{
		Ctx: params.Ctx, Registry: params.Registry, Serial: serial, RelPath: "trip/MVIMG_1.jpg",
	})
	if err != nil {
		t.Fatal(err)
	}
	defer opened.Video.Close()
	played, err := io.ReadAll(opened.Video)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(played, clip) || opened.Size != int64(len(clip)) || opened.Name != "MVIMG_1.mp4" {
		t.Fatalf("opened %q, %d bytes, which is not the embedded video", opened.Name, opened.Size)
	}
	for relPath, wantErr := range map[string]error{
		"trip/plain.jpg": photos.ErrNoMotionVideo, "trip/shared.jpg": photos.ErrMotionVideoMissing,
	} {
		if _, err := photos.OpenMotionVideo(photos.OpenMotionVideoParams{
			Ctx: params.Ctx, Registry: params.Registry, Serial: serial, RelPath: relPath,
		}); !errors.Is(err, wantErr) {
			t.Fatalf("open %s: err = %v, want %v", relPath, err, wantErr)
		}
	}

	// A library hashed before motion photos were read has rows that were
	// never looked at. The next pass looks, and re-hashes nothing.
	for relPath := range want {
		if err := params.Queries.SetPhotoMotionVideo(params.Ctx, db.SetPhotoMotionVideoParams{
			MotionVideoBytes: sql.NullInt64{}, DeviceSerial: serial, RelPath: relPath,
		}); err != nil {
			t.Fatal(err)
		}
	}
	if got := badged(); got["trip/MVIMG_1.jpg"] {
		t.Fatal("badged before the file was looked at")
	}
	result, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if result.Hashed != 0 || result.Dated != 3 || result.Failed != 0 {
		t.Fatalf("second pass = %+v, want three photos looked at and none hashed", result)
	}
	if got := badged(); fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("badged after the second pass = %v, want %v", got, want)
	}
	if result, err = photos.BackfillHashes(params); err != nil || result.Hashed+result.Dated+result.Failed != 0 {
		t.Fatalf("third pass = %+v, %v, want nothing to do", result, err)
	}
}

// TestMotionVideo_MetadataAndRangedPlayback: a motion photo's metadata
// describes its embedded video, GET /photos/motion-video plays exactly those
// bytes and honors a Range, and a plain still or a photo whose video was
// removed answers 404 while its metadata still loads (#3502).
func TestMotionVideo_MetadataAndRangedPlayback(t *testing.T) {
	t.Parallel()
	clip, err := os.ReadFile("../videos/testdata/h264-gop12.mp4")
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

	reg, mem := testkit.NewMemRegistry(t)
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database:    dbtest.NewDB(t),
			VFSRegistry: reg,
		})),
	)
	for name, data := range map[string][]byte{"MVIMG_1.jpg": motion, "shared.jpg": still, "plain.jpg": still[len(xmp)+6:]} {
		if err := mem.Write(context.Background(), "/"+name, bytes.NewReader(data), vfs.WriteOptions{ContentType: "image/jpeg"}); err != nil {
			t.Fatal(err)
		}
	}

	get := func(route, name, byteRange string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/photos/"+route+"?relPath="+url.QueryEscape(name), nil)
		if byteRange != "" {
			req.Header.Set("Range", byteRange)
		}
		w := httptest.NewRecorder()
		engine.ServeHTTP(w, req)
		return w
	}
	motionVideo := func(name string) *photos.MotionVideoInfo {
		t.Helper()
		w := get("metadata", name, "")
		if w.Code != http.StatusOK {
			t.Fatalf("metadata of %s returned %d: %s", name, w.Code, w.Body.String())
		}
		var body photos.PhotoMetadataJSON
		if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
			t.Fatal(err)
		}
		return body.MotionVideo
	}

	if info := motionVideo("MVIMG_1.jpg"); info == nil || info.Size != int64(len(clip)) || info.Reason != "" || info.VideoCodec != "h264" {
		t.Fatalf("motion photo's metadata = %+v", info)
	}
	if info := motionVideo("shared.jpg"); info == nil || info.Reason != photos.MotionVideoMissing {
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

func seedFile(t *testing.T, mem *vfstest.MemVFS, p, content string) {
	t.Helper()
	if err := mem.Write(context.Background(), p, strings.NewReader(content), vfs.WriteOptions{}); err != nil {
		t.Fatalf("seed %s: %v", p, err)
	}
}

func readFile(t *testing.T, mem *vfstest.MemVFS, p string) string {
	t.Helper()
	f, err := mem.Open(context.Background(), p)
	if err != nil {
		t.Fatalf("open %s: %v", p, err)
	}
	defer f.Close()
	b, err := io.ReadAll(f)
	if err != nil {
		t.Fatalf("read %s: %v", p, err)
	}
	return string(b)
}

// TestExportClip_CopiesTheClipIntoTheFolder: the clip beside the photo lands
// in the chosen folder under its own name, a second export is numbered rather
// than replacing the first, and the photo and its clip are untouched.
func TestExportClip_CopiesTheClipIntoTheFolder(t *testing.T) {
	t.Parallel()
	engine, mem := newPhotosEngineWithNS(t)
	ctx := context.Background()
	seedFile(t, mem, "/camera/IMG_1.HEIC", "still")
	seedFile(t, mem, "/camera/IMG_1.mov", "clip")
	if err := mem.MkdirAll(ctx, "/keep"); err != nil {
		t.Fatal(err)
	}

	body, _ := json.Marshal(map[string]string{"relPath": "camera/IMG_1.HEIC", "destDir": "/keep"})
	want := []string{"keep/IMG_1.mov", "keep/IMG_1_(1).mov"}
	for _, wantPath := range want {
		w := doPhotosReq(engine, http.MethodPost, "/api/v1/photos/export-clip", body)
		if w.Code != http.StatusOK {
			t.Fatalf("export returned %d: %s", w.Code, w.Body.String())
		}
		var resp struct {
			RelPath string `json:"relPath"`
		}
		if err := json.Unmarshal(w.Body.Bytes(), &resp); err != nil {
			t.Fatal(err)
		}
		if resp.RelPath != wantPath {
			t.Errorf("relPath = %q, want %q", resp.RelPath, wantPath)
		}
		if got := readFile(t, mem, "/"+resp.RelPath); got != "clip" {
			t.Errorf("%s holds %q, want the clip", resp.RelPath, got)
		}
	}
	if got := readFile(t, mem, "/camera/IMG_1.HEIC"); got != "still" {
		t.Errorf("the photo changed: %q", got)
	}
	if got := readFile(t, mem, "/camera/IMG_1.mov"); got != "clip" {
		t.Errorf("the original clip changed: %q", got)
	}
}

func TestExportClip_Refusals(t *testing.T) {
	t.Parallel()
	engine, mem := newPhotosEngineWithNS(t)
	ctx := context.Background()
	seedFile(t, mem, "/camera/IMG_1.HEIC", "still")
	seedFile(t, mem, "/camera/IMG_1.mov", "clip")
	seedFile(t, mem, "/camera/alone.jpg", "still")
	if err := mem.MkdirAll(ctx, "/keep"); err != nil {
		t.Fatal(err)
	}

	for name, tc := range map[string]struct {
		body map[string]string
		want int
	}{
		"a photo with no clip":     {map[string]string{"relPath": "camera/alone.jpg", "destDir": "keep"}, http.StatusNotFound},
		"a folder that is missing": {map[string]string{"relPath": "camera/IMG_1.HEIC", "destDir": "nowhere"}, http.StatusNotFound},
		"a destination that is a file": {
			map[string]string{"relPath": "camera/IMG_1.HEIC", "destDir": "camera/alone.jpg"}, http.StatusBadRequest,
		},
		"no relPath": {map[string]string{"destDir": "keep"}, http.StatusBadRequest},
	} {
		t.Run(name, func(t *testing.T) {
			body, _ := json.Marshal(tc.body)
			w := doPhotosReq(engine, http.MethodPost, "/api/v1/photos/export-clip", body)
			if w.Code != tc.want {
				t.Errorf("got %d, want %d: %s", w.Code, tc.want, w.Body.String())
			}
		})
	}
}

// TestExportClip_MotionPhoto: the video embedded in a motion photo is written
// out as <name>.mp4, numbered on a second export, and the photo keeps its
// bytes. A photo with neither a sidecar nor an embedded video, or whose
// embedded video is gone, has no clip (#4520).
func TestExportClip_MotionPhoto(t *testing.T) {
	t.Parallel()
	clip := motionClip(t)
	stripped := microVideoJPEG(photoJPEG(t, 2), clip)
	stripped = stripped[:len(stripped)-len(clip)]
	libraryPhotos := map[string][]byte{
		"trip/MVIMG_1.jpg":   microVideoJPEG(photoJPEG(t, 1), clip),
		"trip/container.jpg": containerJPEG(photoJPEG(t, 4), clip, []byte("gain map")),
		"trip/motion.heic":   motionHEIC(clip),
		"trip/samsung.jpg":   samsungTrailer(photoJPEG(t, 5), clip),
		"trip/plain.jpg":     photoJPEG(t, 3),
		"trip/shared.jpg":    stripped,
	}
	params := backfillLibrary(t, libraryPhotos)
	const serial = "USB-PHOTOS"
	fsys, err := vfs.FilesFS(params.Registry, serial)
	if err != nil {
		t.Fatal(err)
	}
	if err := fsys.MkdirAll(params.Ctx, "keep"); err != nil {
		t.Fatal(err)
	}
	read := func(relPath string) []byte {
		t.Helper()
		f, err := fsys.Open(params.Ctx, relPath)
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
	export := func(relPath string) (photos.ExportClipResult, error) {
		return photos.ExportClip(photos.ExportClipParams{
			Ctx: params.Ctx, Registry: params.Registry, Serial: serial, RelPath: relPath, DestDir: "keep",
		})
	}

	for relPath, want := range map[string][]string{
		"trip/MVIMG_1.jpg":   {"keep/MVIMG_1.mp4", "keep/MVIMG_1_(1).mp4"},
		"trip/container.jpg": {"keep/container.mp4"},
		"trip/motion.heic":   {"keep/motion.mp4"},
		"trip/samsung.jpg":   {"keep/samsung.mp4"},
	} {
		for _, wantPath := range want {
			result, err := export(relPath)
			if err != nil {
				t.Fatalf("export %s: %v", relPath, err)
			}
			if result.RelPath != wantPath {
				t.Fatalf("export %s landed at %q, want %q", relPath, result.RelPath, wantPath)
			}
			if !bytes.Equal(read(wantPath), clip) {
				t.Fatalf("%s is not the embedded video", wantPath)
			}
		}
		if !bytes.Equal(read(relPath), libraryPhotos[relPath]) {
			t.Fatalf("exporting changed %s", relPath)
		}
	}

	for _, relPath := range []string{"trip/plain.jpg", "trip/shared.jpg"} {
		if _, err := export(relPath); !errors.Is(err, photos.ErrNoClip) {
			t.Fatalf("export %s: err = %v, want ErrNoClip", relPath, err)
		}
	}
}

// TestExportClip_UnreadableSidecarFallsBackToEmbedded: when a sibling video is
// present beside a motion photo but the caller may not read it, ExportClip
// falls back to the video embedded in the photo. A plain photo with only an
// unreadable sidecar still reports ErrNoClip.
func TestExportClip_UnreadableSidecarFallsBackToEmbedded(t *testing.T) {
	t.Parallel()
	embeddedClip := motionClip(t)
	sidecarBytes := []byte("unreadable-sidecar-video")
	libraryPhotos := map[string][]byte{
		"trip/MVIMG_1.jpg": microVideoJPEG(photoJPEG(t, 1), embeddedClip),
		"trip/MVIMG_1.mp4": sidecarBytes,
		"trip/live.jpg":    photoJPEG(t, 2),
		"trip/live.mp4":    sidecarBytes,
	}
	params := backfillLibrary(t, libraryPhotos)
	const serial = "USB-PHOTOS"
	fsys, err := vfs.FilesFS(params.Registry, serial)
	if err != nil {
		t.Fatal(err)
	}
	if err := fsys.MkdirAll(params.Ctx, "keep"); err != nil {
		t.Fatal(err)
	}

	var checked []string
	denySidecar := func(clipRelPath string) bool {
		checked = append(checked, clipRelPath)
		return false
	}

	result, err := photos.ExportClip(photos.ExportClipParams{
		Ctx:          params.Ctx,
		Registry:     params.Registry,
		Serial:       serial,
		RelPath:      "trip/MVIMG_1.jpg",
		DestDir:      "keep",
		ClipReadable: denySidecar,
	})
	if err != nil {
		t.Fatalf("export motion photo with unreadable sidecar: %v", err)
	}
	if result.RelPath != "keep/MVIMG_1.mp4" {
		t.Fatalf("export landed at %q, want %q", result.RelPath, "keep/MVIMG_1.mp4")
	}
	if len(checked) != 1 || checked[0] != "trip/MVIMG_1.mp4" {
		t.Fatalf("ClipReadable called with %v, want [trip/MVIMG_1.mp4]", checked)
	}
	f, err := fsys.Open(params.Ctx, result.RelPath)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	got, err := io.ReadAll(f)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, embeddedClip) {
		t.Fatalf("%s does not match the embedded video", result.RelPath)
	}

	checked = nil
	if _, err := photos.ExportClip(photos.ExportClipParams{
		Ctx:          params.Ctx,
		Registry:     params.Registry,
		Serial:       serial,
		RelPath:      "trip/live.jpg",
		DestDir:      "keep",
		ClipReadable: denySidecar,
	}); !errors.Is(err, photos.ErrNoClip) {
		t.Fatalf("export sidecar-only photo with unreadable sidecar: err = %v, want ErrNoClip", err)
	}
	if len(checked) != 1 || checked[0] != "trip/live.mp4" {
		t.Fatalf("ClipReadable called with %v, want [trip/live.mp4]", checked)
	}
}
