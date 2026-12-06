package thumbnailutil

import (
	"bytes"
	"context"
	"fmt"
	"image"
	"io"
	"log/slog"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/videoutil"
)

// Generate renders the thumbnail of a file in a namespace and commits it to
// the cache. It is the one generation path for a library file: an image is
// decoded from the namespace through [GenerateFromReader], which stores its
// hashes; a camera RAW gets its thumbnail from the JPEG preview it carries, read
// from the namespace, and hashed there too; a video's representative keyframe is decoded
// in-process from its host path, capped to the tier's longer side, and then
// cropped the same way a photo is.
func Generate(params GenerateParams) (GenerateResult, error) {
	documentMedia := photoutil.IsDocumentMedia(params.Ctx, params.FS, params.RelPath)
	if !params.IsVideo && !photoutil.IsRawFile(params.RelPath) {
		source, err := params.FS.Open(params.Ctx, params.RelPath)
		if err != nil {
			return GenerateResult{}, fmt.Errorf("open %s: %w", params.RelPath, err)
		}
		defer source.Close()
		queries := params.Queries
		if documentMedia {
			queries = nil
		}
		return GenerateFromReader(GenerateFromReaderParams{
			Queries:          queries,
			Serial:           params.Serial,
			RelPath:          params.RelPath,
			Reader:           source,
			Ext:              params.Ext,
			Width:            params.Width,
			Height:           params.Height,
			RotationQuarters: params.RotationQuarters,
			CachedPath:       params.CachedPath,
		})
	}

	var result *photoutil.GenerateThumbnailResult
	var err error
	if params.IsVideo {
		result, err = videoThumbnail(params)
	} else {
		result, err = photoutil.GenerateRawThumbnail(photoutil.GenerateRawThumbnailParams{
			Ctx: params.Ctx, FS: params.FS, RelPath: params.RelPath,
			Width: params.Width, Height: params.Height,
		})
	}
	if err != nil {
		return GenerateResult{}, err
	}

	// Apply server-side rotation so the cached thumbnail matches the
	// orientation the user has set.
	if params.RotationQuarters != 0 {
		result.Thumbnail = photoutil.ApplyRotation(result.Thumbnail, params.RotationQuarters)
	}

	if !params.IsVideo && params.Queries != nil && !documentMedia {
		if source, err := params.FS.Open(params.Ctx, params.RelPath); err != nil {
			slog.Warn("thumbnail: could not open photo to hash it", "path", params.RelPath, "err", err)
		} else {
			storeHashes(params.Queries, params.Serial, params.RelPath, result.DHash, source)
			source.Close()
		}
	}

	_, quality := cacheEncoding(params.Ext, params.Height)
	modTime, err := writeCache(params.CachedPath, result.Thumbnail, false, quality)
	if err != nil {
		return GenerateResult{}, err
	}
	return GenerateResult{CachedModTime: modTime}, nil
}

// GenerateFromReader renders the thumbnail for an already-open source stream
// and commits it to the cache. A source it cannot decode comes back as
// [ErrUnsupportedSource].
func GenerateFromReader(params GenerateFromReaderParams) (GenerateResult, error) {
	result, err := photoutil.GenerateThumbnailFromReader(params.Reader, params.Ext, params.Width, params.Height)
	if err != nil {
		return GenerateResult{}, fmt.Errorf("%w: %w", ErrUnsupportedSource, err)
	}

	if params.RotationQuarters != 0 {
		result.Thumbnail = photoutil.ApplyRotation(result.Thumbnail, params.RotationQuarters)
	}

	if params.Queries != nil {
		storeHashes(params.Queries, params.Serial, params.RelPath, result.DHash, params.Reader)
	}

	encodePNG, quality := cacheEncoding(params.Ext, params.Height)
	modTime, err := writeCache(params.CachedPath, result.Thumbnail, encodePNG, quality)
	if err != nil {
		return GenerateResult{}, err
	}
	return GenerateResult{CachedModTime: modTime}, nil
}

// BufferSource holds a source that cannot seek, such as an archive entry, in
// memory so [GenerateFromReader] can take it. It reads at most
// [MaxBufferedSourceBytes]; a larger source is [ErrUnsupportedSource] rather
// than a truncated image.
func BufferSource(r io.Reader) (io.ReadSeeker, error) {
	data, err := io.ReadAll(io.LimitReader(r, MaxBufferedSourceBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > MaxBufferedSourceBytes {
		return nil, fmt.Errorf("%w: source is over %d bytes", ErrUnsupportedSource, MaxBufferedSourceBytes)
	}
	return bytes.NewReader(data), nil
}

// storeHashes records a photo's hashes for duplicate detection. A failure is
// logged rather than returned: it must not cost the caller its thumbnail.
func storeHashes(queries db.Querier, serial, relPath, dhash string, source io.ReadSeeker) {
	if _, err := photoutil.StorePhotoHashes(photoutil.StorePhotoHashesParams{
		Ctx: context.Background(), Queries: queries,
		Serial: serial, RelPath: relPath, DHash: dhash, Source: source,
	}); err != nil {
		slog.Warn("thumbnail: could not store photo hashes", "path", relPath, "serial", serial, "err", err)
	}
}

// videoThumbnail produces the cropped thumbnail image of a video from its
// keyframe, which the decoder reads by host path.
func videoThumbnail(params GenerateParams) (*photoutil.GenerateThumbnailResult, error) {
	hostPath, err := photoutil.HostPath(params.Ctx, params.FS, params.RelPath)
	if err != nil {
		return nil, err
	}
	frame, err := videoFrame(params.Ctx, hostPath, params.Width, params.Height)
	if err != nil {
		return nil, err
	}
	return photoutil.GenerateThumbnailFromImage(frame, params.Width, params.Height)
}

// videoFrame decodes a representative frame of a video: the keyframe nearest
// 2s in, or nearest a tenth of the way through a video too short for that to
// land inside it. width and height are the thumbnail tier; the frame's longer
// side is capped to the larger of the two before it is cropped. A codec the
// device has no decoder for comes back as [videoutil.ErrNoDecoder].
func videoFrame(ctx context.Context, videoPath string, width, height uint) (image.Image, error) {
	at := 2 * time.Second
	if info, err := videoutil.Probe(ctx, videoPath); err == nil {
		at = min(at, info.Duration/10)
	}
	frame, err := videoutil.Keyframe(videoutil.KeyframeParams{
		Source:       videoPath,
		At:           at,
		MaxDimension: int(max(width, height)),
	})
	if err != nil {
		return nil, fmt.Errorf("decode video frame: %w", err)
	}
	return frame.Image, nil
}
