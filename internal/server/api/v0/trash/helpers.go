package v0_trash

import (
	"errors"

	"github.com/autobutler-org/quark/pkg/util/trashutil"
	"github.com/gin-gonic/gin"
)

// trashDevice addresses the trash of the device serial names, through the
// VFS registry (#2641).
func (r *router) trashDevice(c *gin.Context, serial string) trashutil.Device {
	return trashutil.Device{
		Ctx:      c.Request.Context(),
		Registry: r.deps.VFSRegistry,
		Serial:   serial,
	}
}

// bindTrashItems reads a restore or delete body, which must name at least one item.
func bindTrashItems(bind func(any) error) (trashItemsRequest, error) {
	var req trashItemsRequest
	if err := bind(&req); err != nil {
		return req, errors.New("invalid request body")
	}
	if len(req.Items) == 0 {
		return req, errors.New("items must name at least one item")
	}
	return req, nil
}
