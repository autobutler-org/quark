package files_test

import (
	"context"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/pkg/vfs"
	"github.com/autobutler-org/quark/pkg/vfs/vfstest"
)

// A ?format=jpeg download of a HEIC or HEIF serves the stored bytes: the client
// makes a JPEG copy itself, with the photo's EXIF (#4188). Any other image is
// converted.
func TestOpenVFSDownload_ServesHEICAsStored(t *testing.T) {
	ctx := context.Background()
	fsys := vfstest.NewMemVFS("files")
	cases := map[string]struct {
		contentType string
		want        files.DownloadKind
	}{
		"IMG_1.HEIC": {"image/heic", files.DownloadContents},
		"IMG_2.heif": {"image/heif", files.DownloadContents},
		"scan.tiff":  {"image/tiff", files.DownloadJPEG},
	}
	for name, tc := range cases {
		if err := fsys.Write(ctx, name, strings.NewReader("x"), vfs.WriteOptions{ContentType: tc.contentType}); err != nil {
			t.Fatal(err)
		}
		got, err := files.OpenVFSDownload(files.OpenVFSDownloadParams{Ctx: ctx, FS: fsys, FilePath: name, WantsJPEG: true})
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if got.Kind != tc.want {
			t.Errorf("%s: kind = %s, want %s", name, got.Kind, tc.want)
		}
		if tc.want == files.DownloadContents && (got.FileName != name || got.ContentType != tc.contentType) {
			t.Errorf("%s: served as %s (%s), want it as stored", name, got.FileName, got.ContentType)
		}
	}
}
