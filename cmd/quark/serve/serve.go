// Package serve is the quark serve subcommand: it builds the default dependency graph and starts the HTTP server,
// over plain HTTP when --insecure is set and with an operator's certificate when --tls-cert and --tls-key are.
package serve

import (
	"context"
	"fmt"
	"os"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/server"
	"github.com/autobutler-org/quark/pkg/util/memutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/spf13/cobra"
)

func Cmd() *cobra.Command {
	var (
		insecure bool
		tlsCert  string
		tlsKey   string
	)

	cmd := &cobra.Command{
		Use:   "serve",
		Short: "Start the Quark server",
		Long:  `The serve command starts the Quark server, allowing you to interact with the Quark system through its API.`,
		RunE: func(cmd *cobra.Command, args []string) error {
			// QUARK_INSECURE=true is equivalent to --insecure, useful for
			// Makefile targets and CI without modifying command-line args.
			if !insecure && os.Getenv("QUARK_INSECURE") == "true" {
				insecure = true
			}
			if tlsCert == "" {
				tlsCert = os.Getenv("QUARK_TLS_CERT")
			}
			if tlsKey == "" {
				tlsKey = os.Getenv("QUARK_TLS_KEY")
			}
			// Before anything allocates: the heap collects near its live
			// set instead of growing to twice it (#2761).
			if limit, err := memutil.ApplyGoLimit(memutil.ApplyGoLimitParams{}); err != nil {
				fmt.Printf("Warning: no Go memory limit set: %v\n", err)
			} else if !limit.FromEnv {
				fmt.Printf("Go memory limit: %d MiB, %d%% of %d MiB RAM\n",
					limit.Limit>>20, memutil.GoLimitPercent, limit.TotalRAM>>20)
			}
			fmt.Println("Starting Quark server...")
			dbCfg, err := db.ConfigFromEnv()
			if err != nil {
				return fmt.Errorf("failed to read database configuration: %w", err)
			}
			if dbCfg.Backend == db.Postgres {
				ctx := cmd.Context()
				if ctx == nil {
					ctx = context.Background()
				}
				migration, err := db.AutoMigrateSQLiteToPostgres(ctx, db.AutoMigrateParams{
					DataDir:     storageutil.GetDataDir(),
					PostgresURL: dbCfg.PostgresURL,
				})
				if err != nil {
					return fmt.Errorf("failed to migrate SQLite database to PostgreSQL: %w", err)
				}
				if migration.Action != db.AutoMigrateNoOp {
					fmt.Println(migration.Summary())
				}
			}
			deps, err := server.DefaultDeps()
			if err != nil {
				return fmt.Errorf("failed to initialize dependencies: %w", err)
			}
			if err := server.StartServer(deps, server.StartOptions{Insecure: insecure, TLSCert: tlsCert, TLSKey: tlsKey}); err != nil {
				return fmt.Errorf("failed to start server: %w", err)
			}
			return nil
		},
	}

	cmd.Flags().BoolVar(&insecure, "insecure", false, "Disable TLS and serve over plain HTTP (for local development only). Also enabled via QUARK_INSECURE=true env var.")
	cmd.Flags().StringVar(&tlsCert, "tls-cert", "", "Serve this PEM certificate instead of a generated self-signed one; needs --tls-key. Reloaded when it changes on disk. Also read from QUARK_TLS_CERT.")
	cmd.Flags().StringVar(&tlsKey, "tls-key", "", "PEM private key for --tls-cert. Also read from QUARK_TLS_KEY.")

	return cmd
}
