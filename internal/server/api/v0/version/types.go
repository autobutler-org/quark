package v0_version

import (
	"net/http"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/updateutil"
	"github.com/danielgtaylor/huma/v2"
)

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

type router struct{}

func (r *router) Routes() []*serverutil.Route {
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

// adminRouter holds the route that installs a version and restarts the Quark.
type adminRouter struct{}

func (r *adminRouter) Routes() []*serverutil.Route {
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
