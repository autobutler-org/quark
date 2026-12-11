// cspell:words thumbversionutil

package v0_users

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/pkg/util/avatarutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
	"github.com/autobutler-org/quark/pkg/util/thumbnailutil"
	"github.com/autobutler-org/quark/pkg/util/thumbversionutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getAvatar(c *gin.Context) *serverutil.Response {
	userID, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || userID <= 0 {
		return serverutil.BadRequest(errors.New("the user id must be a positive integer"))
	}
	opened, err := avatarutil.Open(avatarutil.OpenParams{
		DataDir: storageutil.GetDataDir(),
		UserID:  userID,
	})
	if errors.Is(err, avatarutil.ErrNotFound) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer opened.File.Close()

	etag := thumbnailutil.ETagFromModTime(opened.UpdatedAt)
	c.Header("ETag", etag)
	c.Header("Cache-Control", thumbversionutil.CacheControl(c.Query("v"), thumbversionutil.AvatarVersion(opened.UpdatedAt)))
	c.Header("Content-Type", opened.ContentType)
	if c.GetHeader("If-None-Match") == etag {
		c.Status(http.StatusNotModified)
		return nil
	}
	http.ServeContent(c.Writer, c.Request, "", opened.UpdatedAt, opened.File)
	return nil
}
