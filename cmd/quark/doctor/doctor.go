// Package doctor is the quark doctor subcommand, which probes optional host
// software and prints a human-readable capability report.
package doctor

import (
	"fmt"

	"github.com/autobutler-org/quark/pkg/util/doctorutil"
	"github.com/spf13/cobra"
)

// Cmd returns the `quark doctor` cobra command. It always exits 0 because every
// checked dependency is optional by definition.
func Cmd() *cobra.Command {
	return CmdWithParams(doctorutil.RunParams{})
}

// CmdWithParams constructs the `quark doctor` command with custom RunParams
// (used by tests to inject deterministic probes).
func CmdWithParams(params doctorutil.RunParams) *cobra.Command {
	return &cobra.Command{
		Use:   "doctor",
		Short: "Check optional host software and report feature availability",
		Long:  "Probes optional host dependencies and platform capabilities, printing which features work and how to fix missing ones. Always exits 0.",
		RunE: func(cmd *cobra.Command, _ []string) error {
			p := params
			if p.Ctx == nil {
				p.Ctx = cmd.Context()
			}
			report := doctorutil.Run(p).Report
			_, _ = fmt.Fprint(cmd.OutOrStdout(), doctorutil.RenderText(report))
			return nil
		},
	}
}
