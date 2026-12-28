package chat

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"testing/iotest"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestAttachmentPathRejectsTraversal(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	for _, id := range []string{"", "..", "../" + strings.Repeat("a", 61), strings.Repeat("A", 64), strings.Repeat("a", 63), strings.Repeat("g", 64)} {
		if _, err := AttachmentPath(dir, 1, id); !errors.Is(err, ErrInvalidAttachment) {
			t.Errorf("AttachmentPath(%q) = %v, want ErrInvalidAttachment", id, err)
		}
	}
	got, err := AttachmentPath(dir, 7, strings.Repeat("ab", 32))
	if err != nil {
		t.Fatal(err)
	}
	want := filepath.Join(dir, "chat-attachments", "7", strings.Repeat("ab", 32))
	if got != want {
		t.Errorf("AttachmentPath = %s, want %s", got, want)
	}
	if _, err := os.Stat(filepath.Join(dir, "chat-attachments")); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("AttachmentPath touched the disk: %v", err)
	}
}

// TestWriteAttachmentWithoutHardLinks is #4050: on a data directory that
// refuses link(2), an Azure Files SMB share answering EOPNOTSUPP, an upload
// still lands, still private, and a second upload of the same id is still
// refused without touching the first.
func TestWriteAttachmentWithoutHardLinks(t *testing.T) {
	t.Cleanup(storageutil.FailHardLinksForTesting(syscall.EOPNOTSUPP))
	path, err := AttachmentPath(t.TempDir(), 1, strings.Repeat("ab", 32))
	if err != nil {
		t.Fatal(err)
	}
	n, err := writeAttachment(path, strings.NewReader("ciphertext"))
	if err != nil {
		t.Fatalf("write without hard links: %v", err)
	}
	if n != int64(len("ciphertext")) {
		t.Errorf("wrote %d bytes, want %d", n, len("ciphertext"))
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if perm := info.Mode().Perm(); perm != 0o600 {
		t.Errorf("attachment mode %o, want 600", perm)
	}
	if _, err := writeAttachment(path, strings.NewReader("other")); !errors.Is(err, ErrAttachmentExists) {
		t.Errorf("second write = %v, want ErrAttachmentExists", err)
	}
	if got, err := os.ReadFile(path); err != nil || string(got) != "ciphertext" {
		t.Errorf("attachment = %q, %v; want the first upload kept", got, err)
	}
}

// TestWriteAttachmentInterruptedLeavesNoFile checks that an upload interrupted
// mid-stream leaves no partial or temporary file on disk and lets a retry write
// the full body cleanly (#3480).
func TestWriteAttachmentInterruptedLeavesNoFile(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	path, err := AttachmentPath(dir, 1, strings.Repeat("cd", 32))
	if err != nil {
		t.Fatal(err)
	}
	readErr := errors.New("connection reset mid-upload")
	interrupted := io.MultiReader(
		strings.NewReader("partial-ciphertext"),
		iotest.ErrReader(readErr),
	)
	if _, err := writeAttachment(path, interrupted); !errors.Is(err, readErr) {
		t.Fatalf("interrupted write err = %v, want %v", err, readErr)
	}
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("partial attachment left on disk: %v", err)
	}
	entries, err := os.ReadDir(filepath.Dir(path))
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 0 {
		t.Fatalf("leftover temp files after interrupted write: %d", len(entries))
	}

	n, err := writeAttachment(path, strings.NewReader("recovered"))
	if err != nil || n != int64(len("recovered")) {
		t.Fatalf("retry write = (%d, %v), want (%d, nil)", n, err, len("recovered"))
	}
	got, err := os.ReadFile(path)
	if err != nil || string(got) != "recovered" {
		t.Fatalf("recovered file = (%q, %v), want %q", got, err, "recovered")
	}
}
