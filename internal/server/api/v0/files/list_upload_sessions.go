package v0_files

import (
	"errors"

	v0 "github.com/autobutler-org/quark/internal/server/api/v0"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/uploadutil"

	"github.com/gin-gonic/gin"
)

func (r *router) listUploadSessions(c *gin.Context) *serverutil.Response {
	store := r.deps.UploadSessions
	if store == nil {
		return serverutil.InternalServerError(errors.New("upload sessions are not configured"))
	}

	result := store.ListSessions(uploadutil.ListSessionsParams{UserID: v0.OptionalCallerID(c)})
	response := listUploadSessionsResponse{
		Active:   make([]uploadSessionSummaryResponse, 0, len(result.Active)),
		Finished: make([]uploadSessionSummaryResponse, 0, len(result.Finished)),
	}
	for _, summary := range result.Active {
		response.Active = append(response.Active, uploadSessionJSON(summary))
	}
	for _, summary := range result.Finished {
		response.Finished = append(response.Finished, uploadSessionJSON(summary))
	}
	return serverutil.Ok().WithData(response)
}
