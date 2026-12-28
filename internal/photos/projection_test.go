package photos_test

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"image"
	"image/jpeg"
	"math"
	"net/http"
	"testing"

	"github.com/bep/imagemeta"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/db/dbtest"
	"github.com/autobutler-org/quark/internal/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// TestGetMetadata_Projection: GET /photos/metadata says a panorama is one,
// and leaves projection out for a flat photo (#4192).
func TestGetMetadata_Projection(t *testing.T) {
	t.Parallel()
	ctx := context.Background()
	reg, mem := testkit.NewMemRegistry(t)
	for name, size := range map[string]image.Rectangle{
		"pano.jpg": image.Rect(0, 0, 120, 20),
		"flat.jpg": image.Rect(0, 0, 40, 30),
	} {
		var buf bytes.Buffer
		if err := jpeg.Encode(&buf, image.NewGray(size), nil); err != nil {
			t.Fatal(err)
		}
		if err := mem.Write(ctx, name, &buf, vfs.WriteOptions{}); err != nil {
			t.Fatal(err)
		}
	}
	engine := testkit.NewTestEngine(
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(photos.NewRouter(photos.Deps{
			Database:    dbtest.NewDB(t),
			VFSRegistry: reg,
		})),
	)

	metadata := func(relPath string) photos.PhotoMetadataJSON {
		t.Helper()
		w := doPhotosReq(engine, http.MethodGet, "/api/v1/photos/metadata?relPath="+relPath, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("metadata of %s returned %d: %s", relPath, w.Code, w.Body.String())
		}
		var meta photos.PhotoMetadataJSON
		if err := json.Unmarshal(w.Body.Bytes(), &meta); err != nil {
			t.Fatal(err)
		}
		return meta
	}

	if p := metadata("pano.jpg").Projection; p == nil || p.Kind != photos.ProjectionPanorama {
		t.Errorf("pano.jpg projection = %+v, want a panorama", p)
	}
	if p := metadata("flat.jpg").Projection; p != nil {
		t.Errorf("flat.jpg projection = %+v, want none", p)
	}
}

// plainJPEG encodes a gray JPEG of the given size, a photo with no metadata.
func plainJPEG(t *testing.T, width, height int) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewGray(image.Rect(0, 0, width, height)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

// gpanoAttrs is a Photo Sphere XMP description, written the way a Pixel
// phone or a 360 camera does: the GPano namespace declared on the element.
func gpanoAttrs(attrs string) string {
	return `xmlns:GPano="http://ns.google.com/photos/1.0/panorama/" ` + attrs + `/>`
}

func TestDetectProjection_FromXMP(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name   string
		data   []byte
		want   *photos.ProjectionInfo
		reason string
	}{
		{
			name: "photo sphere",
			data: withXMP(plainJPEG(t, 64, 32), gpanoAttrs(
				`GPano:ProjectionType="equirectangular" GPano:UsePanoramaViewer="True" `+
					`GPano:FullPanoWidthPixels="64" GPano:FullPanoHeightPixels="32" `+
					`GPano:CroppedAreaImageWidthPixels="64" GPano:CroppedAreaImageHeightPixels="32" GPano:CroppedAreaTopPixels="0"`)),
			want: &photos.ProjectionInfo{Kind: photos.ProjectionSphere, CoverTop: 0, CoverBottom: 1},
		},
		{
			name: "photo sphere missing the sky and the ground",
			data: withXMP(plainJPEG(t, 64, 24), gpanoAttrs(
				`GPano:ProjectionType="equirectangular" `+
					`GPano:FullPanoWidthPixels="64" GPano:FullPanoHeightPixels="32" `+
					`GPano:CroppedAreaImageWidthPixels="64" GPano:CroppedAreaImageHeightPixels="24" GPano:CroppedAreaTopPixels="4"`)),
			want: &photos.ProjectionInfo{Kind: photos.ProjectionSphere, CoverTop: 0.125, CoverBottom: 0.875},
		},
		{
			name:   "360 camera writing only the projection",
			data:   withXMP(plainJPEG(t, 64, 32), gpanoAttrs(`GPano:ProjectionType="equirectangular"`)),
			want:   &photos.ProjectionInfo{Kind: photos.ProjectionSphere, CoverTop: 0, CoverBottom: 1},
			reason: "the tag alone marks a sphere",
		},
		{
			name: "partial view is a panorama",
			data: withXMP(plainJPEG(t, 48, 16), gpanoAttrs(
				`GPano:ProjectionType="equirectangular" `+
					`GPano:FullPanoWidthPixels="96" GPano:FullPanoHeightPixels="48" `+
					`GPano:CroppedAreaImageWidthPixels="48" GPano:CroppedAreaImageHeightPixels="16" GPano:CroppedAreaTopPixels="16"`)),
			want:   &photos.ProjectionInfo{Kind: photos.ProjectionPanorama, CoverTop: 0, CoverBottom: 1},
			reason: "it covers half the sphere's width",
		},
		{
			name:   "cylindrical projection is a panorama",
			data:   withXMP(plainJPEG(t, 40, 20), gpanoAttrs(`GPano:ProjectionType="cylindrical"`)),
			want:   &photos.ProjectionInfo{Kind: photos.ProjectionPanorama, CoverTop: 0, CoverBottom: 1},
			reason: "any GPano projection is a panorama",
		},
		{
			name: "6:1 phone panorama without tags",
			data: plainJPEG(t, 120, 20),
			want: &photos.ProjectionInfo{Kind: photos.ProjectionPanorama, CoverTop: 0, CoverBottom: 1},
		},
		{
			name:   "2:1 photo without tags stays flat",
			data:   plainJPEG(t, 64, 32),
			reason: "a crop to 2:1 is not a sphere",
		},
		{
			name: "ordinary photo stays flat",
			data: plainJPEG(t, 40, 30),
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			exif, err := photos.DecodeExif(bytes.NewReader(tc.data), imagemeta.JPEG)
			if err != nil {
				t.Fatalf("DecodeExif: %v", err)
			}
			got := photos.DetectProjection(exif)
			switch {
			case tc.want == nil && got != nil:
				t.Fatalf("got %+v, want flat (%s)", *got, tc.reason)
			case tc.want != nil && (got == nil || *got != *tc.want):
				t.Fatalf("got %+v, want %+v (%s)", got, *tc.want, tc.reason)
			}
		})
	}
}

func TestDetectProjection_OrientationTurnsATallFileWide(t *testing.T) {
	t.Parallel()
	// A panorama shot holding the phone sideways is stored tall and turned by
	// its EXIF orientation.
	tall := &photos.ExifData{Width: 20, Height: 120, Orientation: 6}
	if got := photos.DetectProjection(tall); got == nil || got.Kind != photos.ProjectionPanorama {
		t.Fatalf("got %+v, want a panorama", got)
	}
	upright := &photos.ExifData{Width: 20, Height: 120, Orientation: 1}
	if got := photos.DetectProjection(upright); got != nil {
		t.Fatalf("got %+v, want flat for a tall photo", got)
	}
}

func TestDetectProjection_NilData(t *testing.T) {
	t.Parallel()
	if got := photos.DetectProjection(nil); got != nil {
		t.Fatalf("got %+v, want nil", got)
	}
}

// TestProjection_RecordedAndListed walks panoramas through the library: the
// backfill records each photo's projection, the listing reports it on the
// panorama and the sphere and on no flat photo, and a library hashed before
// projections were read has them read without anything being re-hashed
// (#4505).
func TestProjection_RecordedAndListed(t *testing.T) {
	t.Parallel()
	sphere := withXMP(plainJPEG(t, 64, 32), gpanoAttrs(`GPano:ProjectionType="equirectangular"`))
	params := backfillLibrary(t, map[string][]byte{
		"trip/sphere.jpg": sphere, "trip/pano.jpg": plainJPEG(t, 120, 20), "trip/flat.jpg": photoJPEG(t, 1),
	})
	const serial = "USB-PHOTOS"
	if _, err := photos.BackfillHashes(params); err != nil {
		t.Fatal(err)
	}

	system, err := accessutil.Load(accessutil.LoadParams{Principal: accessutil.System})
	if err != nil {
		t.Fatal(err)
	}
	listed := func() map[string]string {
		t.Helper()
		listing, err := photos.ListPhotos(photos.ListPhotosParams{
			Ctx: params.Ctx, Registry: params.Registry, Queries: params.Queries,
			Access: system.Access, Limit: math.MaxInt,
		})
		if err != nil {
			t.Fatal(err)
		}
		out := map[string]string{}
		for _, photo := range listing.Photos {
			out[photo.RelPath] = photo.Projection
		}
		return out
	}
	want := map[string]string{
		"trip/sphere.jpg": photos.ProjectionSphere, "trip/pano.jpg": photos.ProjectionPanorama, "trip/flat.jpg": "",
	}
	if got := listed(); fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("listed = %v, want %v", got, want)
	}

	// Rows stored before projections were read hold NULL. The next pass
	// reads them from the headers alone.
	for relPath := range want {
		if err := params.Queries.SetPhotoProjection(params.Ctx, db.SetPhotoProjectionParams{
			Projection: sql.NullString{}, DeviceSerial: serial, RelPath: relPath,
		}); err != nil {
			t.Fatal(err)
		}
	}
	if got := listed(); got["trip/sphere.jpg"] != "" || got["trip/pano.jpg"] != "" {
		t.Fatalf("listed before the files were read = %v", got)
	}
	result, err := photos.BackfillHashes(params)
	if err != nil {
		t.Fatal(err)
	}
	if result.Hashed != 0 || result.Dated != 3 || result.Failed != 0 {
		t.Fatalf("second pass = %+v, want three photos read and none hashed", result)
	}
	if got := listed(); fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("listed after the second pass = %v, want %v", got, want)
	}
	if result, err = photos.BackfillHashes(params); err != nil || result.Hashed+result.Dated+result.Failed != 0 {
		t.Fatalf("third pass = %+v, %v, want nothing to do", result, err)
	}
}
