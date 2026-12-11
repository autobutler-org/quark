package v0_photos_test

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/jpeg"
	"net/http"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
	v0_photos "github.com/autobutler-org/quark/internal/server/api/v0/photos"
	"github.com/autobutler-org/quark/internal/testkit"
	"github.com/autobutler-org/quark/pkg/util/deputil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// TestGetMetadata_Projection: GET /photos/metadata says a panorama is one,
// and leaves projection out for a flat photo (#4192).
func TestGetMetadata_Projection(t *testing.T) {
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
	deps := deputil.NewDependencies().WithVFSRegistry(reg).WithDatabase(dbtest.NewDB(t))
	engine := testkit.NewTestEngine(
		testkit.WithDeps(deps),
		testkit.WithSystemPrincipal(),
		testkit.WithRouter(v0_photos.NewRouter()),
	)

	metadata := func(relPath string) v0_photos.PhotoMetadataJSON {
		t.Helper()
		w := doPhotosReq(engine, http.MethodGet, "/api/v0/photos/metadata?relPath="+relPath, nil)
		if w.Code != http.StatusOK {
			t.Fatalf("metadata of %s returned %d: %s", relPath, w.Code, w.Body.String())
		}
		var meta v0_photos.PhotoMetadataJSON
		if err := json.Unmarshal(w.Body.Bytes(), &meta); err != nil {
			t.Fatal(err)
		}
		return meta
	}

	if p := metadata("pano.jpg").Projection; p == nil || p.Kind != photoutil.ProjectionPanorama {
		t.Errorf("pano.jpg projection = %+v, want a panorama", p)
	}
	if p := metadata("flat.jpg").Projection; p != nil {
		t.Errorf("flat.jpg projection = %+v, want none", p)
	}
}
