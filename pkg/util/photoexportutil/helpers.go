package photoexportutil

// cspell:ignore photoexportutil

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"path"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/vfs"
)

// renderFormat is the photoutil format o.Format encodes as.
func (o Options) renderFormat() photoutil.RenderFormat {
	if o.Format == FormatPNG {
		return photoutil.RenderPNG
	}
	return photoutil.RenderJPEG
}

// renderFunc encodes a photo to w.
type renderFunc func(w io.Writer) (photoutil.RenderResult, error)

// openRender opens a photo and returns what renders it as o asks, and what
// closes it. A missing photo is [ErrPhotoNotFound]; one that cannot be
// decoded fails the render with [ErrNotAnImage].
func openRender(ctx context.Context, queries db.Querier, registry vfs.Registry, photo Photo, o Options) (renderFunc, func(), error) {
	fsys, err := photoutil.DeviceFS(registry, photo.Serial)
	if err != nil {
		return nil, nil, ErrPhotoNotFound
	}
	quarters, err := rotationOf(ctx, queries, photo)
	if err != nil {
		return nil, nil, err
	}
	file, err := fsys.Open(ctx, accessutil.Canonical(photo.RelPath))
	if errors.Is(err, vfs.ErrNotFound) || errors.Is(err, vfs.ErrIsDirectory) {
		return nil, nil, ErrPhotoNotFound
	}
	if err != nil {
		return nil, nil, fmt.Errorf("open %s: %w", photo.RelPath, err)
	}
	policy := o.Metadata
	if policy == "" {
		policy = photoutil.MetadataRemoveLocation
	}
	render := func(w io.Writer) (photoutil.RenderResult, error) {
		if _, err := file.Seek(0, io.SeekStart); err != nil {
			return photoutil.RenderResult{}, errors.Join(photoutil.ErrRenderNotStarted, err)
		}
		result, err := photoutil.Render(photoutil.RenderParams{
			Src: file, RotationQuarters: quarters, LongEdge: o.LongEdge, Format: o.renderFormat(),
			Quality: o.Quality, Metadata: policy, Dst: w,
		})
		if errors.Is(err, photoutil.ErrRenderNotStarted) {
			return result, errors.Join(ErrNotAnImage, err)
		}
		return result, err
	}
	return render, func() { _ = file.Close() }, nil
}

// rotationOf is the viewer's saved turn for a photo, zero when none is saved.
func rotationOf(ctx context.Context, queries db.Querier, photo Photo) (int64, error) {
	quarters, err := queries.GetPhotoRotation(ctx, db.GetPhotoRotationParams{
		DeviceSerial: photo.Serial, RelPath: photo.RelPath,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("get photo rotation: %w", err)
	}
	return quarters, nil
}

// writeNew writes what render encodes to a new file in dir named name,
// numbered " (1)", " (2)", ... before its extension while that is taken, and
// returns its path. A name already taken is refused before the render
// starts, so trying the next one costs nothing; one taken while the render
// streamed into it costs a second render.
func writeNew(ctx context.Context, fsys vfs.VFS, dir, name, contentType string, render renderFunc) (string, photoutil.RenderResult, error) {
	ext := path.Ext(name)
	stem := name[:len(name)-len(ext)]
	for i := 0; i <= maxNames; i++ {
		dest := path.Join(dir, name)
		if i > 0 {
			dest = path.Join(dir, fmt.Sprintf("%s (%d)%s", stem, i, ext))
		}
		dest = accessutil.Canonical(dest)
		content := &lazyRender{render: render}
		err := fsys.Write(ctx, dest, content, vfs.WriteOptions{IfNoneMatch: "*", ContentType: contentType})
		result, renderErr := content.wait()
		switch {
		case renderErr != nil:
			return "", result, renderErr
		case errors.Is(err, vfs.ErrConflict):
			continue
		case err != nil:
			return "", result, fmt.Errorf("write %s: %w", dest, err)
		}
		return dest, result, nil
	}
	return "", photoutil.RenderResult{}, ErrNoFreeName
}
