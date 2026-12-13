package system

import (
	"context"
	"net/http"
	"runtime/debug"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
	"github.com/autobutler-org/quark/pkg/util/versionutil"
	"github.com/danielgtaylor/huma/v2"
)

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
	}
}

func NewVersionRouter() serverutil.Router {
	return &versionRouter{}
}
