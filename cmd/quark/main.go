// Command quark is the Quark binary: quark serve runs the API and the embedded web app, quark auth-key derives the key
// a script signs in with, quark move-to-postgres copies the SQLite database into PostgreSQL, quark bundle moves a whole
// install to a new one, quark doctor reports optional dependency availability, and quark version reports the build.
package main

import (
	"fmt"
	"os"

	"github.com/autobutler-org/quark/cmd/quark/authkey"
	"github.com/autobutler-org/quark/cmd/quark/bundle"
	"github.com/autobutler-org/quark/cmd/quark/doctor"
	"github.com/autobutler-org/quark/cmd/quark/movetopostgres"
	"github.com/autobutler-org/quark/cmd/quark/openapi"
	"github.com/autobutler-org/quark/cmd/quark/serve"
	"github.com/autobutler-org/quark/cmd/quark/version"

	"github.com/spf13/cobra"
)

func main() {
	// Errors go to stderr, once, so $(quark auth-key ...) never captures one.
	rootCmd := &cobra.Command{Use: "quark", SilenceErrors: true}
	rootCmd.AddCommand(version.Cmd(), serve.Cmd(), authkey.Cmd(), doctor.Cmd(), movetopostgres.Cmd(), bundle.Cmd(), openapi.Cmd())
	if err := rootCmd.Execute(); err != nil {
		fmt.Fprintln(os.Stderr, "Error:", err)
		os.Exit(1)
	}
}
