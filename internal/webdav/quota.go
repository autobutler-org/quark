package webdav

import (
	"context"
	"errors"
	"io"

	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// errQuotaExceeded is returned by quotaGuardReader when a streaming upload
// exceeds the drive's available space (after reserving the internal drive
// safety margin). WriteFileAtomic cleans up its temp file on read error and
// handlePut maps this sentinel to 507 Insufficient Storage.
var errQuotaExceeded = errors.New("webdav: upload exceeds available drive space")

// spaceUsageReporter is an optional VFS extension (used by tests with fake
// filesystems) that reports deterministic used and available bytes.
type spaceUsageReporter interface {
	SpaceUsage(ctx context.Context) (usedBytes, availableBytes uint64, err error)
}

type driveQuota struct {
	availableBytes uint64
	usedBytes      uint64
	hasAvailable   bool
	hasUsed        bool
}

// driveFreeMargin returns the headroom reserved on a drive before accepting
// WebDAV writes. The internal drive keeps 64 MiB free so PostgreSQL and WAL
// cannot wedge; removable USB drives reserve 0 bytes.
func driveFreeMargin(serial string) uint64 {
	if serial == "" {
		return internalDriveFreeMarginBytes
	}
	return 0
}

// availableSpaceForWrite returns how many bytes a write to (serial, fsys) may
// consume while respecting the drive's safety margin.
func availableSpaceForWrite(ctx context.Context, fsys vfs.VFS, serial string) (uint64, bool) {
	var rawFree uint64
	switch r := fsys.(type) {
	case spaceUsageReporter:
		_, avail, err := r.SpaceUsage(ctx)
		if err != nil {
			return 0, false
		}
		rawFree = avail
	case vfs.SpaceReporter:
		free, err := r.FreeSpace(ctx)
		if err != nil {
			return 0, false
		}
		rawFree = free
	default:
		return 0, false
	}

	margin := driveFreeMargin(serial)
	if rawFree <= margin {
		return 0, true
	}
	return rawFree - margin, true
}

// computeDriveQuota calculates RFC 4331 DAV:quota-available-bytes and
// DAV:quota-used-bytes for a drive, reading fresh free space from VFS and
// matching volume capacity from StorageService when available.
func computeDriveQuota(ctx context.Context, fsys vfs.VFS, storage *storageutil.StorageService, serial string) driveQuota {
	if reporter, ok := fsys.(spaceUsageReporter); ok {
		used, rawAvail, err := reporter.SpaceUsage(ctx)
		if err != nil {
			return driveQuota{}
		}
		margin := driveFreeMargin(serial)
		avail := uint64(0)
		if rawAvail > margin {
			avail = rawAvail - margin
		}
		return driveQuota{
			availableBytes: avail,
			usedBytes:      used,
			hasAvailable:   true,
			hasUsed:        true,
		}
	}

	reporter, ok := fsys.(vfs.SpaceReporter)
	if !ok {
		return driveQuota{}
	}
	rawFree, err := reporter.FreeSpace(ctx)
	if err != nil {
		return driveQuota{}
	}
	margin := driveFreeMargin(serial)
	avail := uint64(0)
	if rawFree > margin {
		avail = rawFree - margin
	}
	q := driveQuota{
		availableBytes: avail,
		hasAvailable:   true,
	}

	if storage != nil {
		if managed, err := storage.GetManagedDevices(); err == nil {
			for _, dev := range managed {
				if !deviceMatchesSerial(dev, serial) {
					continue
				}
				switch {
				case dev.TotalBytes > 0 && dev.TotalBytes >= rawFree:
					q.usedBytes = dev.TotalBytes - rawFree
					q.hasUsed = true
				case dev.UsedBytes > 0:
					q.usedBytes = dev.UsedBytes
					q.hasUsed = true
				}
				break
			}
		}
	}
	// Finder and Windows File Explorer both require DAV:quota-used-bytes beside
	// DAV:quota-available-bytes to compute total volume capacity. When a drive
	// reports fresh FreeSpace but no static TotalBytes (for example a mount
	// not yet probed or a minimal test fixture), report 0 used so
	// used+available remains non-negative and valid per RFC 4331.
	if !q.hasUsed {
		q.usedBytes = 0
		q.hasUsed = true
	}
	return q
}

func deviceMatchesSerial(dev storageutil.ManagedDevice, serial string) bool {
	if serial == "" {
		return dev.IsInternal
	}
	return dev.UsbInfo != nil && dev.UsbInfo.GetSerial() == serial
}

// quotaGuardReader enforces an upper bound on bytes streamed from r without
// buffering. When the stream attempts to deliver more than remaining bytes,
// Read returns errQuotaExceeded so vfs.VFS.Write aborts and cleans up its
// atomic temp file.
type quotaGuardReader struct {
	r         io.Reader
	remaining uint64
}

func (q *quotaGuardReader) Read(p []byte) (int, error) {
	if q.r == nil {
		return 0, io.EOF
	}
	if len(p) == 0 {
		return 0, nil
	}
	n, err := q.r.Read(p)
	if n > 0 {
		if uint64(n) > q.remaining {
			return 0, errQuotaExceeded
		}
		q.remaining -= uint64(n)
	}
	return n, err
}
