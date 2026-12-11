package v0_photos

import (
	"errors"
	"log/slog"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/photoutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

func (r *router) getMapTile(c *gin.Context) *serverutil.Response {
	tile, err := photoutil.OpenMapTile(photoutil.OpenMapTileParams{
		Z: c.Param("z"), X: c.Param("x"), Y: c.Param("y"),
	})
	if errors.Is(err, photoutil.ErrNoMapTile) {
		return serverutil.NotFound(err)
	}
	if err != nil {
		return serverutil.InternalServerError(err)
	}
	defer func() {
		if err := tile.Reader.Close(); err != nil {
			slog.Warn("photos: closing a map tile failed", "err", err)
		}
	}()
	c.Header("Cache-Control", "private, max-age=86400")
	c.Header("X-Content-Type-Options", "nosniff")
	c.DataFromReader(http.StatusOK, tile.Size, "image/png", tile.Reader, nil)
	return nil
}
