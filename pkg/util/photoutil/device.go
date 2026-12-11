package photoutil

import (
	"context"
	"fmt"

	"github.com/autobutler-org/quark/pkg/vfs"
)

// HostPath is the host path of relPath on fsys, for an external tool (dcraw,
// exiftool) that can only take a path. A namespace not backed by a
// host directory has none, and is [vfs.ErrNotFound] for a file an external
// tool would need.
func HostPath(ctx context.Context, fsys vfs.VFS, relPath string) (string, error) {
	pather, ok := fsys.(vfs.HostPather)
	if !ok {
		return "", fmt.Errorf("%w: %s has no host path", vfs.ErrNotFound, relPath)
	}
	return pather.HostPath(ctx, relPath)
}
