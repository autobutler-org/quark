package v0_version

import (
	"context"
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/updateutil"
)

func (r *router) listVersions(_ context.Context, input *listVersionsInput) (*listVersionsOutput, error) {
	result, err := updateutil.ListPossibleUpdatesFromDefaultSources(input.All)
	if err != nil {
		return nil, serverutil.NewHttpError(http.StatusInternalServerError, err.Error())
	}

	return &listVersionsOutput{Body: result.Versions}, nil
}
