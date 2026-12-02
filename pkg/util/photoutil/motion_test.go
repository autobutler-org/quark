// cspell:words mpvd SEFH SEFT ftyp MVIMG xmpmeta

package photoutil_test

import (
	"bytes"
	"database/sql"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
)

// motionClip is a real MP4, the video a motion photo carries.
func motionClip(t *testing.T) []byte {
	t.Helper()
	clip, err := os.ReadFile("../videoutil/testdata/h264-gop12.mp4")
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
		{name: "video removed, note kept", file: "shared.jpg", data: stripped, wantErr: photoutil.ErrMotionVideoMissing},
		{name: "offset pointing at the still", file: "wrong.jpg", data: withXMP(still, `GCamera:MicroVideo="1" GCamera:MicroVideoOffset="40"/>`), wantErr: photoutil.ErrMotionVideoMissing},
		{name: "offset past the start of the file", file: "huge.jpg", data: withXMP(still, `GCamera:MicroVideo="1" GCamera:MicroVideoOffset="99999999999"/>`), wantErr: photoutil.ErrMotionVideoMissing},
		{name: "a PNG is never read", file: "shot.png", data: microVideoJPEG(still, clip)},
		{name: "empty file", file: "empty.jpg", data: nil},
		{name: "truncated trailer", file: "cut.jpg", data: append(append([]byte{}, still...), "\xff\xff\xff\x7fSEFT"...)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			video, err := photoutil.FindMotionVideo(bytes.NewReader(tc.data), int64(len(tc.data)), tc.file)
			if !errors.Is(err, tc.wantErr) {
				t.Fatalf("err = %v, want %v", err, tc.wantErr)
			}
			if !tc.want {
				if video != (photoutil.MotionVideo{}) {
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
	clip := motionClip(t)
	motion := microVideoJPEG(photoJPEG(t, 1), clip)
	stripped := microVideoJPEG(photoJPEG(t, 2), clip)
	stripped = stripped[:len(stripped)-len(clip)]
	params := backfillLibrary(t, map[string][]byte{
		"trip/MVIMG_1.jpg": motion, "trip/plain.jpg": photoJPEG(t, 3), "trip/shared.jpg": stripped,
	})
	const serial = "USB-PHOTOS"
	if _, err := photoutil.BackfillHashes(params); err != nil {
		t.Fatal(err)
	}

	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	badged := func() map[string]bool {
		t.Helper()
		listing, err := photoutil.ListPhotos(photoutil.ListPhotosParams{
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

	metadata := func(relPath string) *photoutil.MotionVideoInfo {
		t.Helper()
		result, err := photoutil.Metadata(photoutil.MetadataParams{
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
	if info := metadata("trip/shared.jpg"); info == nil || info.Reason != photoutil.MotionVideoMissing {
		t.Fatalf("a photo whose video was removed = %+v, want reason missing", info)
	}

	opened, err := photoutil.OpenMotionVideo(photoutil.OpenMotionVideoParams{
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
		"trip/plain.jpg": photoutil.ErrNoMotionVideo, "trip/shared.jpg": photoutil.ErrMotionVideoMissing,
	} {
		if _, err := photoutil.OpenMotionVideo(photoutil.OpenMotionVideoParams{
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
	result, err := photoutil.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if result.Hashed != 0 || result.Dated != 3 || result.Failed != 0 {
		t.Fatalf("second pass = %+v, want three photos looked at and none hashed", result)
	}
	if got := badged(); fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("badged after the second pass = %v, want %v", got, want)
	}
	if result, err = photoutil.BackfillHashes(params); err != nil || result.Hashed+result.Dated+result.Failed != 0 {
		t.Fatalf("third pass = %+v, %v, want nothing to do", result, err)
	}
}
