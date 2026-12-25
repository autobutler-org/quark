package backup

import (
	"errors"
	"fmt"
	"io/fs"
	"path/filepath"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

// writeRestoredChatAttachment streams one chat attachment from the
// repository into the data directory, as the chat wrote it: 0600, and never
// over a file that is already there. The content is the ciphertext the
// sender's device made; nothing here reads it.
func writeRestoredChatAttachment(dataDir string, entry DriveRestoreEntry) error {
	rel := filepath.FromSlash(entry.Path)
	if !filepath.IsLocal(rel) {
		return fmt.Errorf("chat attachment %q is outside the attachments folder", entry.Path)
	}
	dst := filepath.Join(chatAttachmentsDir(dataDir), rel)
	err := storageutil.WriteFileAtomicExclusivePerm(dst, entry.Content, 0o600)
	if errors.Is(err, fs.ErrExist) {
		return nil
	}
	if err != nil {
		return fmt.Errorf("copy chat attachment %s: %w", entry.Path, err)
	}
	return nil
}
