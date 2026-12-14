package photos

import (
	"bytes"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"io"
	"time"

	"github.com/autobutler-org/quark/internal/db"
)

// MaxKeyFrameBytes is the largest key photo a client may upload: a frame of
// a Live Photo's clip, which is at most 4K, as a JPEG.
const MaxKeyFrameBytes = 4 << 20

// MaxKeyFrameEdge is the longest side a key photo may have. A Live Photo's
// clip is 1920 or 1440 pixels on its long side; 4096 leaves room for a 4K
// motion photo and refuses a full-size photo passed off as a frame.
const MaxKeyFrameEdge = 4096

// ErrInvalidKeyFrame reports a key photo that is not a JPEG of a frame's
// size, or an offset before the clip starts.
var ErrInvalidKeyFrame = errors.New("invalid key photo")

// KeyFrame is the key photo an account sees for a Live Photo (#4159): the
// frame of its motion it shows in place of the camera's still.
type KeyFrame struct {
	// ID is the row the image is read from.
	ID int64
	// OffsetMs is the frame's time in the clip, in milliseconds.
	OffsetMs int64
	// Shared marks the choice of someone who can write the photo, the one
	// every account sees unless it made its own.
	Shared bool
	// Mine marks the caller's own choice.
	Mine bool
	// Version changes each time a frame is chosen, so a thumbnail URL that
	// names it changes too.
	Version string
	// HasImage is false when the row came back from a backup without the
	// rendered frame, which a client renders again.
	HasImage bool
}

// GetKeyFrameParams names the photo and the account looking at it.
type GetKeyFrameParams struct {
	Ctx     context.Context
	Queries db.Querier
	UserID  int64
	Serial  string
	RelPath string
}

// GetKeyFrame reads the key photo an account sees for a photo: its own
// choice when it made one, or else the shared one. found is false for a
// photo showing the camera's still: no frame was chosen, or the account
// chose the still over the shared frame.
func GetKeyFrame(params GetKeyFrameParams) (keyFrame KeyFrame, found bool, err error) {
	if params.Queries == nil {
		return KeyFrame{}, false, nil
	}
	row, err := params.Queries.GetPhotoKeyFrame(params.Ctx, db.GetPhotoKeyFrameParams{
		UserID:       params.UserID,
		DeviceSerial: params.Serial,
		RelPath:      params.RelPath,
	})
	if errors.Is(err, sql.ErrNoRows) {
		return KeyFrame{}, false, nil
	}
	if err != nil {
		return KeyFrame{}, false, fmt.Errorf("get key photo: %w", err)
	}
	// A row without an offset is a choice of the camera's still.
	if !row.OffsetMs.Valid {
		return KeyFrame{}, false, nil
	}
	return KeyFrame{
		ID:       row.ID,
		OffsetMs: row.OffsetMs.Int64,
		Shared:   row.Shared,
		Mine:     row.UserID == params.UserID,
		Version:  row.Version,
		HasImage: row.HasImage,
	}, true, nil
}

// SaveKeyFrameParams is a frame an account chose as a photo's key photo.
type SaveKeyFrameParams struct {
	Ctx context.Context
	// DB is the database the choice is written to in one transaction.
	DB      *sql.DB
	UserID  int64
	Serial  string
	RelPath string
	// OffsetMs is the frame's time in the clip, in milliseconds.
	OffsetMs int64
	// Shared is set when the account may write the photo: its choice
	// replaces the shared one, which everyone sees.
	Shared bool
	// Image is the frame as a JPEG, rendered by the client, at most
	// MaxKeyFrameBytes.
	Image io.Reader
}

// SaveKeyFrame validates a rendered frame and records it as the account's
// key photo for the photo. The photo and its clip are never written. A shared
// choice replaces every other shared one, so there is only ever one. It
// returns the key photo as saved.
func SaveKeyFrame(params SaveKeyFrameParams) (KeyFrame, error) {
	if params.OffsetMs < 0 {
		return KeyFrame{}, fmt.Errorf("%w: offset %d is before the clip starts", ErrInvalidKeyFrame, params.OffsetMs)
	}
	// Bounded by MaxKeyFrameBytes, not by the caller.
	image, err := readKeyFrameImage(params.Image)
	if err != nil {
		return KeyFrame{}, err
	}
	version, err := newKeyFrameVersion()
	if err != nil {
		return KeyFrame{}, err
	}
	err = db.InTx(params.Ctx, params.DB, func(q db.Querier) error {
		if params.Shared {
			if err := q.DeleteSharedPhotoKeyFrames(params.Ctx, db.DeleteSharedPhotoKeyFramesParams{
				DeviceSerial: params.Serial, RelPath: params.RelPath,
			}); err != nil {
				return err
			}
		}
		return q.UpsertPhotoKeyFrame(params.Ctx, db.UpsertPhotoKeyFrameParams{
			UserID:       params.UserID,
			DeviceSerial: params.Serial,
			RelPath:      params.RelPath,
			OffsetMs:     sql.NullInt64{Int64: params.OffsetMs, Valid: true},
			Shared:       params.Shared,
			Version:      version,
			Image:        image,
		})
	})
	if err != nil {
		return KeyFrame{}, fmt.Errorf("save key photo: %w", err)
	}
	saved, _, err := GetKeyFrame(GetKeyFrameParams{
		Ctx: params.Ctx, Queries: db.NewQueries(params.DB),
		UserID: params.UserID, Serial: params.Serial, RelPath: params.RelPath,
	})
	return saved, err
}

// ResetKeyFrameParams names the photo an account puts back to the camera's
// still.
type ResetKeyFrameParams struct {
	Ctx     context.Context
	DB      *sql.DB
	UserID  int64
	Serial  string
	RelPath string
	// Shared is set when the account may write the photo: the shared frame
	// goes, and everyone sees the camera's still again.
	Shared bool
}

// ResetKeyFrame puts a photo back to the camera's still for the account. A
// writer drops the shared frame along with its own choice. An account that
// can only read the photo cannot drop the shared frame, so when there is one
// it keeps a choice of the still for itself.
func ResetKeyFrame(params ResetKeyFrameParams) error {
	err := db.InTx(params.Ctx, params.DB, func(q db.Querier) error {
		if params.Shared {
			if err := q.DeleteSharedPhotoKeyFrames(params.Ctx, db.DeleteSharedPhotoKeyFramesParams{
				DeviceSerial: params.Serial, RelPath: params.RelPath,
			}); err != nil {
				return err
			}
		}
		if err := q.DeletePhotoKeyFrame(params.Ctx, db.DeletePhotoKeyFrameParams{
			UserID: params.UserID, DeviceSerial: params.Serial, RelPath: params.RelPath,
		}); err != nil {
			return err
		}
		if params.Shared {
			return nil
		}
		// With its own choice gone, the account sees the shared frame, if
		// there is one: it keeps the still instead.
		_, err := q.GetPhotoKeyFrame(params.Ctx, db.GetPhotoKeyFrameParams{
			UserID: params.UserID, DeviceSerial: params.Serial, RelPath: params.RelPath,
		})
		if errors.Is(err, sql.ErrNoRows) {
			return nil
		}
		if err != nil {
			return err
		}
		version, err := newKeyFrameVersion()
		if err != nil {
			return err
		}
		return q.UpsertPhotoKeyFrame(params.Ctx, db.UpsertPhotoKeyFrameParams{
			UserID: params.UserID, DeviceSerial: params.Serial, RelPath: params.RelPath, Version: version,
		})
	})
	if err != nil {
		return fmt.Errorf("reset key photo: %w", err)
	}
	return nil
}

// OpenKeyFrameImage reads the rendered frame of the key photo in row id, a
// JPEG of at most MaxKeyFrameBytes. The frame was bounded on the way in, so it
// is read whole.
func OpenKeyFrameImage(ctx context.Context, q db.Querier, id int64) (io.ReadSeeker, error) {
	img, err := q.GetPhotoKeyFrameImage(ctx, id)
	if err != nil {
		return nil, fmt.Errorf("read key photo: %w", err)
	}
	if len(img) == 0 {
		return nil, fmt.Errorf("read key photo: %w", sql.ErrNoRows)
	}
	return bytes.NewReader(img), nil
}

// readKeyFrameImage reads an uploaded frame, refusing one over
// MaxKeyFrameBytes or one that is not a JPEG of a frame's size.
func readKeyFrameImage(r io.Reader) ([]byte, error) {
	if r == nil {
		return nil, fmt.Errorf("%w: no image", ErrInvalidKeyFrame)
	}
	data, err := io.ReadAll(io.LimitReader(r, MaxKeyFrameBytes+1))
	if err != nil {
		return nil, fmt.Errorf("read key photo: %w", err)
	}
	if len(data) > MaxKeyFrameBytes {
		return nil, fmt.Errorf("%w: larger than %d bytes", ErrInvalidKeyFrame, MaxKeyFrameBytes)
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || format != "jpeg" {
		return nil, fmt.Errorf("%w: not a JPEG", ErrInvalidKeyFrame)
	}
	if cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > MaxKeyFrameEdge || cfg.Height > MaxKeyFrameEdge {
		return nil, fmt.Errorf("%w: %dx%d is over %d on a side", ErrInvalidKeyFrame, cfg.Width, cfg.Height, MaxKeyFrameEdge)
	}
	return data, nil
}

// newKeyFrameVersion is a fresh version for a saved choice.
func newKeyFrameVersion() (string, error) {
	var b [6]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", fmt.Errorf("key photo version: %w", err)
	}
	return hex.EncodeToString(b[:]), nil
}

// FromKeyFrameParams asks for a size tier of a Live Photo cut from the key
// photo the caller sees (#4159).
type FromKeyFrameParams struct {
	Ctx context.Context
	// Queries reads the user's rotation for the photo and the frame.
	Queries db.Querier
	// Serial and RelPath identify the photo.
	Serial  string
	RelPath string
	// FilePath is the raw request path, used for the tier's cache key.
	FilePath string
	// KeyFrameID is the row the frame is read from, and KeyFrameVersion the
	// choice's version, part of the tier's cache key.
	KeyFrameID      int64
	KeyFrameVersion string
	Size            Size
}

// FromKeyFrameResult is the tier to serve.
type FromKeyFrameResult struct {
	CachedPath    string
	CachedModTime time.Time
}

// FromKeyFrame serves a size tier of a Live Photo cut from the key photo a
// client rendered of its motion (#4159), turned by the photo's saved rotation
// like every other tier. The preview tier is left unturned, as the viewer
// turns it itself (#4220). The tier is cached under a key that names the
// choice's version, so a new choice never finds an old frame's tier, and an
// entry once written never goes stale: Prepare is given no source time, so
// any entry on disk is a hit.
func FromKeyFrame(params FromKeyFrameParams) (FromKeyFrameResult, error) {
	prepared, err := Prepare(PrepareParams{
		Queries:  params.Queries,
		Serial:   params.Serial,
		RelPath:  params.RelPath,
		FilePath: params.FilePath + "#key:" + params.KeyFrameVersion,
		Size:     params.Size,
	})
	if err != nil {
		return FromKeyFrameResult{}, err
	}
	if prepared.Hit {
		return FromKeyFrameResult{CachedPath: prepared.CachedPath, CachedModTime: prepared.CachedModTime}, nil
	}

	frame, err := OpenKeyFrameImage(params.Ctx, params.Queries, params.KeyFrameID)
	if err != nil {
		return FromKeyFrameResult{}, err
	}
	result, err := GenerateThumbnailFromReader(frame, ".jpg", prepared.Width, prepared.Height)
	if err != nil {
		return FromKeyFrameResult{}, fmt.Errorf("resize key photo: %w", err)
	}
	thumb := result.Thumbnail
	if prepared.RotationQuarters != 0 {
		thumb = ApplyRotation(thumb, prepared.RotationQuarters)
	}
	_, quality := cacheEncoding("", prepared.Height)
	modTime, err := writeCache(prepared.CachedPath, thumb, false, quality)
	if err != nil {
		return FromKeyFrameResult{}, err
	}
	return FromKeyFrameResult{CachedPath: prepared.CachedPath, CachedModTime: modTime}, nil
}
