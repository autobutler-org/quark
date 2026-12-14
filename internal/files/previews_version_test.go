package files_test

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/files"
	"github.com/autobutler-org/quark/internal/versions"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// snapshotThenReplace keeps name's content as a named version, then
// replaces the live file with replacement, so a read that reaches the live
// file shows the replacement. It returns the version's id.
func snapshotThenReplace(t *testing.T, root string, registry vfs.Registry, store *versions.Store, name string, replacement []byte) string {
	t.Helper()
	fsys, err := vfs.FilesFS(registry, "")
	if err != nil {
		t.Fatal(err)
	}
	res, err := store.Snapshot(versions.SnapshotParams{
		Ctx: context.Background(), FS: fsys, Path: name, Kind: versions.KindNamed, Label: "first",
	})
	if err != nil {
		t.Fatalf("snapshot: %v", err)
	}
	if err := os.WriteFile(filepath.Join(root, name), replacement, 0o600); err != nil {
		t.Fatal(err)
	}
	return res.Version.ID
}

func TestPreviewDocumentReadsAVersion(t *testing.T) {
	root, registry := newDocumentFixture(t, documentParts(helloBody))
	store := versions.NewStore(versions.NewStoreParams{})
	id := snapshotThenReplace(t, root, registry, store, "report.docx", nil)
	seedParts(t, root, "report.docx", map[string]string{"word/media/image1.png": "new picture"})
	source := files.DocumentSource{Registry: registry, FilePath: "report.docx", Versions: store, Version: id}

	var out bytes.Buffer
	if _, err := files.PreviewDocument(files.PreviewDocumentParams{
		Ctx: context.Background(), Source: source, Out: &out,
	}); err != nil {
		t.Fatalf("PreviewDocument: %v", err)
	}
	if !strings.Contains(out.String(), "Hello there world") {
		t.Errorf("stream = %q, want the version's text", out.String())
	}

	part, err := files.OpenDocumentPart(files.OpenDocumentPartParams{
		Ctx: context.Background(), Source: source, Part: "word/media/image1.png",
	})
	if err != nil {
		t.Fatalf("open the version's picture: %v", err)
	}
	body, err := io.ReadAll(part.Reader)
	if closeErr := part.Close(); err != nil || closeErr != nil {
		t.Fatalf("read %v, close %v", err, closeErr)
	}
	if string(body) != pngBytes {
		t.Errorf("picture = %q, want the version's", body)
	}
}

func TestPreviewSlidesReadsAVersion(t *testing.T) {
	root, registry := newSlidesFixture(t)
	store := versions.NewStore(versions.NewStoreParams{})
	id := snapshotThenReplace(t, root, registry, store, "talk.pptx", []byte("not a presentation any more"))

	var out bytes.Buffer
	result, err := files.PreviewSlides(files.PreviewSlidesParams{
		Ctx:    context.Background(),
		Source: files.DocumentSource{Registry: registry, FilePath: "talk.pptx", Versions: store, Version: id},
		Out:    &out,
	})
	if err != nil {
		t.Fatalf("preview the version: %v", err)
	}
	if result.Slides != 2 {
		t.Errorf("slides = %d, want the version's 2", result.Slides)
	}
}

func TestPreviewVersionRefusals(t *testing.T) {
	_, registry := newDocumentFixture(t, documentParts(helloBody))
	store := versions.NewStore(versions.NewStoreParams{})
	preview := func(source files.DocumentSource) error {
		_, err := files.PreviewDocument(files.PreviewDocumentParams{
			Ctx: context.Background(), Source: source, Out: io.Discard,
		})
		return err
	}

	var unsupported *files.UnsupportedError
	if err := preview(files.DocumentSource{
		Registry: registry, FilePath: "report.docx", Serial: "usb1", Versions: store, Version: "20260101T000000Z-abcdef",
	}); !errors.As(err, &unsupported) {
		t.Errorf("a version on a removable drive: err = %v, want UnsupportedError", err)
	}
	if err := preview(files.DocumentSource{
		Registry: registry, FilePath: "report.docx", Versions: store, Version: "../../etc/passwd",
	}); !errors.Is(err, versions.ErrInvalidID) {
		t.Errorf("a malformed id: err = %v, want ErrInvalidID", err)
	}
}
