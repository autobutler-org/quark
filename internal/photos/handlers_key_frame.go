package photos

import (
	"errors"
	"fmt"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/accessutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/gin-gonic/gin"
)

// keyFrameResponse is the key photo the caller sees for a Live Photo
// (#4159): a frame of its motion shown in place of the camera's still.
type keyFrameResponse struct {
	// OffsetMs is the frame's time in the clip, in milliseconds.
	OffsetMs int64 `json:"offsetMs"`
	// Shared marks the choice everyone sees, made by someone who can write
	// the photo; without it the choice is the caller's own.
	Shared bool `json:"shared"`
	// Mine marks a choice the caller made.
	Mine bool `json:"mine"`
	// Version changes with each choice. The thumbnail version names it.
	Version string `json:"version"`
	// NeedsImage is set when the choice came back from a backup without its
	// rendered frame: thumbnails show the camera's still until a client
	// renders the frame at OffsetMs and saves it again.
	NeedsImage bool `json:"needsImage,omitempty"`
}

// newKeyFrameResponse is the API's form of a key photo.
func newKeyFrameResponse(k KeyFrame) keyFrameResponse {
	return keyFrameResponse{
		OffsetMs:   k.OffsetMs,
		Shared:     k.Shared,
		Mine:       k.Mine,
		Version:    k.Version,
		NeedsImage: !k.HasImage,
	}
}

// keyFrameFor is the key photo the caller sees for a photo, nil for the
// camera's still. A photo that cannot be a Live Photo is never looked up.
func keyFrameFor(c *gin.Context, queries db.Querier, userID int64, serial, relPath string) (*keyFrameResponse, error) {
	if queries == nil || storageutil.DetermineFileTypeFromPath(relPath) != storageutil.FileTypeImage {
		return nil, nil
	}
	keyFrame, found, err := GetKeyFrame(GetKeyFrameParams{
		Ctx: c.Request.Context(), Queries: queries, UserID: userID, Serial: serial, RelPath: relPath,
	})
	if err != nil || !found {
		return nil, err
	}
	resp := newKeyFrameResponse(keyFrame)
	return &resp, nil
}

// keyFrameAccess checks the caller may see the photo a key frame request
// names, and reports whether it may write it, which makes its choice the one
// everyone sees (#4159).
func (r *router) keyFrameAccess(c *gin.Context, serial, relPath string) (userID int64, shared bool, resp *serverutil.Response) {
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return 0, false, resp
	}
	check := access.Check(serial, relPath, accessutil.Write)
	if !check.Readable {
		return 0, false, serverutil.NotFound(apiutil.ErrPhotoNotFound)
	}
	if _, resp := r.servableView(c, serial, relPath); resp != nil {
		return 0, false, resp
	}
	return access.Principal().UserID, check.Allowed, nil
}

func (r *router) saveKeyFrame(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	serial, relPath := c.Query("serial"), c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}
	if storageutil.DetermineFileTypeFromPath(relPath) != storageutil.FileTypeImage {
		return serverutil.BadRequest(fmt.Errorf("not a photo: %s", relPath))
	}
	offsetMs, err := strconv.ParseInt(c.Query("offsetMs"), 10, 64)
	if err != nil {
		return serverutil.BadRequest(fmt.Errorf("offsetMs: %w", err))
	}

	// Anyone who can see the photo may choose a frame for themselves; the
	// choice of someone who can write it is the one everyone sees.
	userID, shared, resp := r.keyFrameAccess(c, serial, relPath)
	if resp != nil {
		return resp
	}

	file, _, err := c.Request.FormFile("frame")
	if err != nil {
		return serverutil.BadRequest(fmt.Errorf("frame: %w", err))
	}
	defer file.Close()

	saved, err := SaveKeyFrame(SaveKeyFrameParams{
		Ctx:      c.Request.Context(),
		DB:       r.deps.Database.Db,
		UserID:   userID,
		Serial:   serial,
		RelPath:  relPath,
		OffsetMs: offsetMs,
		Shared:   shared,
		Image:    file,
	})
	switch {
	case errors.Is(err, ErrInvalidKeyFrame):
		return serverutil.BadRequest(err)
	case err != nil:
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok().WithData(newKeyFrameResponse(saved))
}

func (r *router) resetKeyFrame(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	serial, relPath := c.Query("serial"), c.Query("relPath")
	if relPath == "" {
		return serverutil.BadRequest(errors.New("relPath is required"))
	}

	userID, shared, resp := r.keyFrameAccess(c, serial, relPath)
	if resp != nil {
		return resp
	}
	if err := ResetKeyFrame(ResetKeyFrameParams{
		Ctx:     c.Request.Context(),
		DB:      r.deps.Database.Db,
		UserID:  userID,
		Serial:  serial,
		RelPath: relPath,
		Shared:  shared,
	}); err != nil {
		return serverutil.InternalServerError(err)
	}
	return serverutil.Ok()
}
