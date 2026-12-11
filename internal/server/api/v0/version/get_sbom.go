package v0_version

import (
	"context"
	"net/http"
	"runtime/debug"

	"github.com/autobutler-org/quark/pkg/util/serverutil"
)

func (r *router) getSbom(_ context.Context, _ *struct{}) (*sbomOutput, error) {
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
