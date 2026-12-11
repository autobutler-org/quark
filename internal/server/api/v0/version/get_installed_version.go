package v0_version

import (
	"context"

	"github.com/autobutler-org/quark/pkg/util/versionutil"
)

func (r *router) getInstalledVersion(_ context.Context, _ *struct{}) (*versionOutput, error) {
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
