package photoutil

import (
	"context"
	"errors"
	"fmt"
	"io"
	"path"

	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrNoClip reports that a photo has no companion clip beside it, none the
// caller may read, and no video embedded in it.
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
	// photo. Nil allows it. A video embedded in the photo is not asked about:
	// it is the photo itself, which the caller has already checked.
	ClipReadable func(clipRelPath string) bool
}

// ExportClipResult is where the copy landed.
type ExportClipResult struct {
	// RelPath is the copy's path, with no leading slash.
	RelPath string
}

// ExportClip copies the companion clip of a paired photo into DestDir under
// the clip's own name, numbered when that name is taken. A motion photo, whose
// clip is embedded in the photo itself, has that video written out as
// <photo name>.mp4. Neither the photo nor its clip is changed, and a copy
// never replaces a file: each name is claimed by the write itself. A photo
// without a clip is [ErrNoClip], a destination that is a file
// [ErrNotAFolder], and a missing destination or a device with no namespace
// [vfs.ErrNotFound].
func ExportClip(params ExportClipParams) (ExportClipResult, error) {
	fsys, err := vfs.FilesFS(params.Registry, params.Serial)
	if err != nil {
		return ExportClipResult{}, err
	}
	var name string
	var write func(dest string) error
	if clip := FindLivePhotoVideo(params.Ctx, fsys, params.RelPath); clip != "" && (params.ClipReadable == nil || params.ClipReadable(clip)) {
		src := accessutil.Canonical(clip)
		name = path.Base(src)
		write = func(dest string) error { return fsys.Copy(params.Ctx, src, dest, vfs.CopyOptions{IfNoneMatch: "*"}) }
	} else {
		embedded, err := OpenMotionVideo(OpenMotionVideoParams{
			Ctx: params.Ctx, Registry: params.Registry, Serial: params.Serial, RelPath: params.RelPath,
		})
		if errors.Is(err, ErrNoMotionVideo) || errors.Is(err, ErrMotionVideoMissing) ||
			errors.Is(err, storageutil.ErrPathNotFound) || errors.Is(err, ErrInvalidRelPath) {
			return ExportClipResult{}, ErrNoClip
		}
		if err != nil {
			return ExportClipResult{}, err
		}
		defer embedded.Video.Close()
		name = embedded.Name
		write = func(dest string) error {
			// A refused name may have read some of the video already.
			if _, err := embedded.Video.Seek(0, io.SeekStart); err != nil {
				return err
			}
			return fsys.Write(params.Ctx, dest, embedded.Video, vfs.WriteOptions{IfNoneMatch: "*"})
		}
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
	var dest string
	for n := 0; ; n++ {
		dest = path.Join(destDir, storageutil.NumberedName(name, n))
		err := write(dest)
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
