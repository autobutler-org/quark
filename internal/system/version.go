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
			Semver:          version.Semver,
			GitCommit:       version.GitCommit,
			GoVersion:       version.GoVersion,
			BuildDate:       version.BuildDate,
			MultiInstance:   r.deps.MultiInstance,
			UpdatesDisabled: r.deps.MultiInstance,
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
	Semver          string `json:"semver"`
	GitCommit       string `json:"gitCommit"`
	GoVersion       string `json:"goVersion"`
	BuildDate       string `json:"buildDate"`
	MultiInstance   bool   `json:"multiInstance"`
	UpdatesDisabled bool   `json:"updatesDisabled"`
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

// VersionDeps holds the dependencies used by the version router.
type VersionDeps struct {
	MultiInstance bool
}

type versionRouter struct {
	deps VersionDeps
}

func (r *versionRouter) Routes() []*serverutil.Route {
	return []*serverutil.Route{
		serverutil.HumaRoute(
			huma.Operation{
				Method:      http.MethodGet,
				Path:        "/version",
				Summary:     "Get installed version",
				Description: "Retrieves the installed version of the application and whether multi-instance mode is enabled (disabling in-app updates in favor of container image deployments).",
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

func NewVersionRouter(deps ...VersionDeps) serverutil.Router {
	var d VersionDeps
	if len(deps) > 0 {
		d = deps[0]
	}
	return &versionRouter{deps: d}
}
