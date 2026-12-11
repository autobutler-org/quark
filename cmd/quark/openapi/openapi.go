// Package openapi is the quark openapi subcommand, which prints the runtime
// OpenAPI 3.1 JSON specification generated from the mounted /api/v0 routers.
package openapi

import (
	"fmt"

	"github.com/autobutler-org/quark/internal/server"
	"github.com/spf13/cobra"
)

func Cmd() *cobra.Command {
	return &cobra.Command{
		Use:   "openapi",
		Short: "Print the runtime OpenAPI 3.1 specification as JSON",
		Long:  "Builds the /api/v0 router graph in memory and writes the resulting OpenAPI 3.1 JSON document to stdout.",
		RunE: func(cmd *cobra.Command, args []string) error {
			data, err := server.OpenAPIJSON()
			if err != nil {
				return err
			}
			_, err = fmt.Fprintln(cmd.OutOrStdout(), string(data))
			return err
		},
	}
}
