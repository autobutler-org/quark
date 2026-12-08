package fileutil

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// ErrModifiedTimeUnsupported reports a device whose namespace cannot hold a
// file's modification time. The handler answers it with 501.
var ErrModifiedTimeUnsupported = errors.New("this device can't keep a file's modification time")

// maxModifiedTimeAhead is how far past now a modification time may be: a
// day, enough for a phone clock running ahead or in another time zone.
const maxModifiedTimeAhead = 24 * time.Hour

// SetModifiedTimeParams dates one file (#3973).
type SetModifiedTimeParams struct {
	// Ctx bounds the change.
	Ctx context.Context
	// Registry holds the namespace of the device Serial names.
	Registry vfs.Registry
	// EventBus is told the file changed. Nil skips the notification.
	EventBus *eventbus.Bus
	// Serial identifies the device, empty for the internal one.
	Serial string
	// FilePath is the file, files-relative. A folder, a trashed item, or an
	// internal path is refused.
	FilePath string
	// ModifiedAt is the new modification time: no earlier than 1970 and no
	// later than a day from now.
	ModifiedAt time.Time
}

// SetModifiedTimeResult reports a dated file.
type SetModifiedTimeResult struct {
	// Info is the file as it stands after the change.
	Info vfs.FileInfo
}

// SetModifiedTime sets a file's modification time and announces the change,
// so the file index and every open client pick up the new date. Access is the
// caller's to check.
func SetModifiedTime(params SetModifiedTimeParams) (SetModifiedTimeResult, error) {
	if climbsOut(params.FilePath) {
		return SetModifiedTimeResult{}, invalidPath(params.FilePath)
	}
	rel := dbRelPath(params.FilePath)
	if rel == "" || internalPath(rel) {
		return SetModifiedTimeResult{}, invalidPath(params.FilePath)
	}
	if params.ModifiedAt.Before(time.Unix(0, 0)) || params.ModifiedAt.After(time.Now().Add(maxModifiedTimeAhead)) {
		return SetModifiedTimeResult{}, &InvalidRequestError{
			Err: fmt.Errorf("modification time %s is before 1970 or more than a day ahead", params.ModifiedAt.Format(time.RFC3339)),
		}
	}
	fsys, err := FilesVFS(params.Registry, params.Serial)
	if err != nil {
		return SetModifiedTimeResult{}, err
	}
	setter, ok := fsys.(vfs.TimeSetter)
	if !ok {
		return SetModifiedTimeResult{}, ErrModifiedTimeUnsupported
	}
	info, err := fsys.Stat(params.Ctx, rel)
	if errors.Is(err, vfs.ErrNotFound) {
		return SetModifiedTimeResult{}, notFound(err)
	}
	if err != nil {
		return SetModifiedTimeResult{}, err
	}
	if info.IsDir {
		return SetModifiedTimeResult{}, &InvalidRequestError{Err: fmt.Errorf("%q is a folder", rel)}
	}
	if err := setter.SetModTime(params.Ctx, rel, params.ModifiedAt); err != nil {
		if errors.Is(err, vfs.ErrNotFound) {
			return SetModifiedTimeResult{}, notFound(err)
		}
		return SetModifiedTimeResult{}, err
	}
	info.ModTime = params.ModifiedAt

	// An upload event is what every file change publishes: the index reads
	// the file and the clients refresh the folder it is in.
	if params.EventBus != nil {
		params.EventBus.Publish(eventbus.Event{
			Kind:         eventbus.EventUpload,
			Path:         rel,
			DeviceSerial: params.Serial,
		})
	}
	return SetModifiedTimeResult{Info: info}, nil
}
