package photoutil

import (
	"context"
	"errors"
	"fmt"
	"path"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrNoClip reports that a photo has no companion clip beside it, or none the
// caller may read.
var ErrNoClip = errors.New("photo has no companion clip")

// ErrNotAFolder reports that an export's destination is not a folder.
var ErrNotAFolder = errors.New("destination is not a folder")

// ExportClipParams names a photo and the folder its companion clip is copied
// into.
type ExportClipParams struct {
	Ctx context.Context
	// Registry holds one namespace per device; the copy is made in Serial's.
	Registry vfs.Registry
	// EventBus hears about the new file. Nil publishes nothing.
	EventBus *eventbus.Bus
	// Serial is the device the photo is on, empty for the internal drive. The
	// copy lands on the same device.
	Serial string
	// RelPath is the photo's path on that device.
	RelPath string
	// DestDir is the folder the copy goes into, which has to exist.
	DestDir string
	// ClipReadable says whether the caller may read the clip found beside the
	// photo. Nil allows it.
	ClipReadable func(clipRelPath string) bool
}

// ExportClipResult is where the copy landed.
type ExportClipResult struct {
	// RelPath is the copy's path, with no leading slash.
	RelPath string
}

// ExportClip copies the companion clip of a paired photo into DestDir under
// the clip's own name, numbered when that name is taken. Neither the photo
// nor its clip is changed, and a copy never replaces a file: each name is
// claimed by the write itself. A photo without a clip is [ErrNoClip], a
// destination that is a file [ErrNotAFolder], and a missing destination or a
// device with no namespace [vfs.ErrNotFound].
func ExportClip(params ExportClipParams) (ExportClipResult, error) {
	fsys, err := DeviceFS(params.Registry, params.Serial)
	if err != nil {
		return ExportClipResult{}, err
	}
	clip := FindLivePhotoVideo(params.Ctx, fsys, params.RelPath)
	if clip == "" || (params.ClipReadable != nil && !params.ClipReadable(clip)) {
		return ExportClipResult{}, ErrNoClip
	}
	destDir := accessutil.Canonical(params.DestDir)
	if destDir != "" {
		info, err := fsys.Stat(params.Ctx, destDir)
		if err != nil {
			return ExportClipResult{}, err
		}
		if !info.IsDir {
			return ExportClipResult{}, ErrNotAFolder
		}
	}
	src := accessutil.Canonical(clip)
	var dest string
	for n := 0; ; n++ {
		dest = path.Join(destDir, storageutil.NumberedName(path.Base(src), n))
		err := fsys.Copy(params.Ctx, src, dest, vfs.CopyOptions{IfNoneMatch: "*"})
		if err == nil {
			break
		}
		if !errors.Is(err, vfs.ErrConflict) {
			return ExportClipResult{}, err
		}
		if n >= maxCopyNames {
			return ExportClipResult{}, fmt.Errorf("no free name for the clip of %s: %w", params.RelPath, err)
		}
	}
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: dest, DeviceSerial: params.Serial})
	}
	return ExportClipResult{RelPath: dest}, nil
}
