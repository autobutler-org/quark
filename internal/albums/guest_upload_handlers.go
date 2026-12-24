package albums

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/autobutler-org/quark/internal/apiutil"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/gin-gonic/gin"
)

type createGuestUploadLinkRequest struct {
	// DeviceSerial names the storage device for the album folder; empty is internal storage.
	DeviceSerial string `json:"deviceSerial,omitempty"`
	// RelPath names the folder uploaded photos land in; empty defaults to
	// <owner home>/Photos/Guest uploads/<album name>.
	RelPath string `json:"relPath,omitempty"`
	// ExpiresInSeconds sets how long the link accepts uploads from now. Omitting
	// it defaults to 7 days (604800); 0 means the link never expires.
	ExpiresInSeconds *int64 `json:"expiresInSeconds,omitempty"`
	// MaxUploads caps how many photos/videos can be added through this link
	// (default 200, max 1000).
	MaxUploads *int64 `json:"maxUploads,omitempty"`
	// MaxBytes caps total bytes uploaded through this link (default 4 GiB, max 20 GiB).
	MaxBytes *int64 `json:"maxBytes,omitempty"`
}

type updateGuestUploadLinkRequest struct {
	// ExpiresInSeconds sets a new expiry from now, or 0 for never expires.
	ExpiresInSeconds *int64 `json:"expiresInSeconds"`
}

func (r *router) listGuestUploadLinks(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	albumID, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || albumID <= 0 {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	res, err := ListGuestUploadLinks(c.Request.Context(), r.deps, access, albumID)
	if err != nil {
		return albumWriteError(err)
	}
	return serverutil.Ok().WithData(res)
}

func (r *router) createGuestUploadLink(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	albumID, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || albumID <= 0 {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	var req createGuestUploadLinkRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errGuestInvalidBody)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	link, err := CreateGuestUploadLink(c.Request.Context(), r.deps, CreateGuestUploadLinkParams{
		Access:           access,
		AlbumID:          albumID,
		DeviceSerial:     req.DeviceSerial,
		RelPath:          req.RelPath,
		ExpiresInSeconds: req.ExpiresInSeconds,
		MaxUploads:       req.MaxUploads,
		MaxBytes:         req.MaxBytes,
	})
	if err != nil {
		return albumWriteError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusCreated).WithData(link)
}

func (r *router) updateGuestUploadLink(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	albumID, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || albumID <= 0 {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	linkID, err := strconv.ParseInt(c.Param("linkId"), 10, 64)
	if err != nil || linkID <= 0 {
		return serverutil.BadRequest(errGuestInvalidID)
	}
	var req updateGuestUploadLinkRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		return serverutil.BadRequest(errGuestInvalidBody)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	link, err := UpdateGuestUploadLinkExpiry(c.Request.Context(), r.deps, access, albumID, linkID, req.ExpiresInSeconds)
	if err != nil {
		return albumWriteError(err)
	}
	return serverutil.Ok().WithData(link)
}

func (r *router) deleteGuestUploadLink(c *gin.Context) *serverutil.Response {
	if resp := apiutil.RequireDatabase(r.deps.Database); resp != nil {
		return resp
	}
	albumID, err := strconv.ParseInt(c.Param("id"), 10, 64)
	if err != nil || albumID <= 0 {
		return serverutil.BadRequest(errors.New("invalid album id"))
	}
	linkID, err := strconv.ParseInt(c.Param("linkId"), 10, 64)
	if err != nil || linkID <= 0 {
		return serverutil.BadRequest(errGuestInvalidID)
	}
	access, resp := apiutil.LoadAccess(c, r.deps.Database, r.deps.Storage)
	if resp != nil {
		return resp
	}
	if err := RevokeGuestUploadLink(c.Request.Context(), r.deps, access, albumID, linkID); err != nil {
		return albumWriteError(err)
	}
	return serverutil.NewResponse().WithStatusCode(http.StatusNoContent)
}
