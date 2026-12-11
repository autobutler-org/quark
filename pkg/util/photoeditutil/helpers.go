package photoeditutil

import (
	"bufio"
	"context"
	"errors"
	"io"
	"net/http"
	"path"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/pkg/util/eventbus"
	"github.com/autobutler-org/quark/pkg/util/sidecarutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

func cleanPath(p string) (string, error) {
	return sidecarutil.CleanPath(p, ErrInvalidPath)
}

// names reports whether a file at p, by its extension, is in this format.
func (f format) names(p string) bool {
	return slices.Contains(f.exts, strings.ToLower(path.Ext(p)))
}

// sniff tells the format of the edited content from its first bytes, without
// consuming them.
func sniff(content *bufio.Reader) (format, error) {
	head, err := content.Peek(sniffLen)
	if err != nil && !errors.Is(err, io.EOF) {
		return format{}, err
	}
	mime := http.DetectContentType(head)
	for _, f := range formats {
		if f.mime == mime {
			return f, nil
		}
	}
	return format{}, ErrUnsupportedFormat
}

// statPhoto is nil for a file at p, and ErrNotFound for a folder or nothing.
func statPhoto(ctx context.Context, fsys vfs.VFS, p string) error {
	info, err := fsys.Stat(ctx, p)
	if err != nil {
		return notFound(err)
	}
	if info.IsDir {
		return ErrNotFound
	}
	return nil
}

func notFound(err error) error {
	return sidecarutil.NotFound(err, ErrNotFound)
}

// publishChanged tells open clients, the indexes and the backup mirror that
// the file at p has new content.
func publishChanged(bus *eventbus.Bus, serial, p string) {
	if bus != nil {
		bus.Publish(eventbus.Event{Kind: eventbus.EventUpload, Path: p, DeviceSerial: serial})
	}
}
