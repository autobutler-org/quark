package system

import (
	"context"
	"errors"
	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/updateutil"
	"github.com/autobutler-org/quark/pkg/util/versionutil"
	"github.com/danielgtaylor/huma/v2"
	"github.com/gin-gonic/gin"
	"net/http"
	"runtime/debug"
)

type UpdateRequest struct {
	Version string `json:"version"`
}

func (r *versionAdminRouter) doUpdate(c *gin.Context) *serverutil.Response {
	params := UpdateParams{}
	if err := c.ShouldBind(&params); err != nil {
		return serverutil.BadRequest(err)
	}
	if params.Version == "" {
		return serverutil.BadRequest(
			errors.New("version parameter is required"),
		)
	}

	if err := updateutil.ApplyUpdate(params.Source, params.Version); err != nil {
		if errors.Is(err, updateutil.ErrUpdateInProgress) {
			return serverutil.Conflict(err)
		}
		return serverutil.InternalServerError(err)
	}

	updateutil.ExitForRestartInBackground()
	return serverutil.Ok().WithData(params)
}

func (r *versionRouter) getInstalledVersion(_ context.Context, _ *struct{}) (*versionOutput, error) {
	version := versionutil.GetVersion()

	return &versionOutput{
		Body: VersionJSON{
			Semver:    version.Semver,
			GitCommit: version.GitCommit,
			GoVersion: version.GoVersion,
			BuildDate: version.BuildDate,
		},
	}, nil
}

func (r *versionRouter) getSbom(_ context.Context, _ *struct{}) (*sbomOutput, error) {
	info, ok := debug.ReadBuildInfo()
	if !ok {
		return nil, serverutil.NewHttpError(http.StatusInternalServerError, "build info unavailable")
	}

	deps := make([]SbomDependencyJSON, 0, len(info.Deps))
	for _, dep := range info.Deps {
		entry := SbomDependencyJSON{
			Path:    dep.Path,
			Version: dep.Version,
			Sum:     dep.Sum,
		}
		if dep.Replace != nil {
			replaced := SbomDependencyJSON{
				Path:    dep.Replace.Path,
				Version: dep.Replace.Version,
				Sum:     dep.Replace.Sum,
			}
			entry.Replace = &replaced
		}
		deps = append(deps, entry)
	}

	return &sbomOutput{
		Body: SbomJSON{
			GoVersion: info.GoVersion,
			Main: SbomModuleJSON{
				Path:    info.Main.Path,
				Version: info.Main.Version,
				Sum:     info.Main.Sum,
			},
			Dependencies: deps,
		},
	}, nil
}

func (r *versionRouter) listVersions(_ context.Context, input *listVersionsInput) (*listVersionsOutput, error) {
	result, err := updateutil.ListPossibleUpdatesFromDefaultSources(input.All)
	if err != nil {
		return nil, serverutil.NewHttpError(http.StatusInternalServerError, err.Error())
	}

	return &listVersionsOutput{Body: result.Versions}, nil
}

// UpdateParams defines the parameters for updating to a specific version
type UpdateParams struct {
	Version string                   `json:"version"`
	Source  *updateutil.UpdateSource `json:"source,omitempty"`
	Force   bool                     `json:"force,omitempty"`
}

// VersionJSON is the JSON representation of the current version
type VersionJSON struct {
	Semver    string `json:"semver"`
	GitCommit string `json:"gitCommit"`
	GoVersion string `json:"goVersion"`
	BuildDate string `json:"buildDate"`
}

// SbomDependencyJSON is a single dependency in the software bill of materials
type SbomDependencyJSON struct {
	Path    string              `json:"path"`
	Version string              `json:"version"`
	Sum     string              `json:"sum,omitempty"`
	Replace *SbomDependencyJSON `json:"replace,omitempty"`
}

// SbomModuleJSON is the main module in the software bill of materials
type SbomModuleJSON struct {
	Path    string `json:"path"`
	Version string `json:"version"`
	Sum     string `json:"sum,omitempty"`
}

// SbomJSON is the full software bill of materials for the Go binary
type SbomJSON struct {
	GoVersion    string               `json:"goVersion"`
	Main         SbomModuleJSON       `json:"main"`
	Dependencies []SbomDependencyJSON `json:"dependencies"`
}

type versionOutput struct {
	Body VersionJSON
}

type sbomOutput struct {
	Body SbomJSON
}

type listVersionsInput struct {
	All bool `query:"all" doc:"Include all versions, including old and development versions"`
}

type listVersionsOutput struct {
	Body []*updateutil.UpdateVersion
}

type versionRouter struct{}

func (r *versionRouter) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.HumaRoute(
			huma.Operation{
				Method:      http.MethodGet,
				Path:        "/version",
				Summary:     "Get installed version",
				Description: "Retrieves the installed version of the application",
				Tags:        []string{"version"},
			},
			r.getInstalledVersion,
		),
		serverutil.HumaRoute(
			huma.Operation{
				Method:      http.MethodGet,
				Path:        "/sbom",
				Summary:     "Get software bill of materials",
				Description: "Returns the Go version and all embedded dependency information from the compiled binary",
				Tags:        []string{"version"},
			},
			r.getSbom,
		),
		serverutil.HumaRoute(
			huma.Operation{
				Method:      http.MethodGet,
				Path:        "/version/available",
				Summary:     "List available versions",
				Description: "Lists all available versions for update",
				Tags:        []string{"version"},
			},
			r.listVersions,
		),
	}
}

// versionAdminRouter holds the route that installs a version and restarts the Quark.
type versionAdminRouter struct{}

func (r *versionAdminRouter) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.ApiRoute(
			http.MethodPost,
			"/version/update",
			r.doUpdate,
			serverutil.WithOperation(serverutil.OperationSpec{
				Summary:         "Perform update",
				Description:     "Installs the version and restarts Quark. A second request while that restart is pending is rejected and does not download again.",
				Tags:            []string{"version"},
				Request:         UpdateParams{},
				RequestRequired: true,
				RequestDesc:     "Update Request",
				Response:        UpdateRequest{},
				Errors:          []int{http.StatusBadRequest, http.StatusConflict, http.StatusInternalServerError},
			}),
		),
	}
}

func NewVersionRouter() serverutil.Router {
	return &versionRouter{}
}

// NewVersionAdminRouter returns the route that updates the Quark. Mount it behind
// middleware.RequireAdmin: it installs software and restarts the appliance.
func NewVersionAdminRouter() serverutil.Router {
	return &versionAdminRouter{}
}
