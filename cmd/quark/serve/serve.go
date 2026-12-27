// Package serve is the quark serve subcommand: it builds the default dependency graph and starts the HTTP server,
// over plain HTTP when --insecure or --multi-instance is set and with an operator's certificate when --tls-cert and --tls-key are.
package serve

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strconv"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/server"
	"github.com/autobutler-org/quark/pkg/util/memutil"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/spf13/cobra"
)

// MultiInstanceEnv names the environment variable that enables multi-instance
// mode (equivalent to --multi-instance).
const MultiInstanceEnv = "QUARK_MULTI_INSTANCE"

// SharedHostEnv names the environment variable that hides the settings of the
// machine Quark runs on (USB storage, SSH access, the hostname, Bluetooth),
// for a Quark that is one service among others there (#5458). The NixOS
// services.quark module sets it.
const SharedHostEnv = "QUARK_SHARED_HOST"

// boolFromEnv reads the boolean variable name. Unset or empty is false.
func boolFromEnv(name string) (bool, error) {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return false, nil
	}
	on, err := strconv.ParseBool(raw)
	if err != nil {
		return false, fmt.Errorf("%s=%q is not a boolean (use true or false)", name, raw)
	}
	return on, nil
}

func Cmd() *cobra.Command {
	var (
		insecure      bool
		multiInstance bool
		tlsCert       string
		tlsKey        string
		dataDir       string
		stateDir      string
	)

	cmd := &cobra.Command{
		Use:   "serve",
		Short: "Start the Quark server",
		Long:  `The serve command starts the Quark server, allowing you to interact with the Quark system through its API.`,
		RunE: func(cmd *cobra.Command, args []string) error {
			// Through the environment, so every reader of a directory agrees.
			for name, dir := range map[string]string{
				storageutil.DataDirEnvVar:  dataDir,
				storageutil.StateDirEnvVar: stateDir,
			} {
				if dir == "" {
					continue
				}
				if err := os.Setenv(name, dir); err != nil {
					return err
				}
			}
			if err := errors.Join(storageutil.ValidateDataDir(), storageutil.ValidateStateDir()); err != nil {
				return err
			}
			// QUARK_INSECURE=true is equivalent to --insecure, useful for
			// Makefile targets and CI without modifying command-line args.
			if !insecure && os.Getenv("QUARK_INSECURE") == "true" {
				insecure = true
			}
			if !multiInstance {
				fromEnv, err := boolFromEnv(MultiInstanceEnv)
				if err != nil {
					return err
				}
				multiInstance = fromEnv
			}
			sharedHost, err := boolFromEnv(SharedHostEnv)
			if err != nil {
				return err
			}
			if tlsCert == "" {
				tlsCert = os.Getenv("QUARK_TLS_CERT")
			}
			if tlsKey == "" {
				tlsKey = os.Getenv("QUARK_TLS_KEY")
			}
			startOpts := server.StartOptions{
				Insecure:      insecure,
				MultiInstance: multiInstance,
				SharedHost:    sharedHost,
				TLSCert:       tlsCert,
				TLSKey:        tlsKey,
				PushRelayURL:  os.Getenv("QUARK_PUSH_RELAY_URL"),
			}
			if err := server.ValidateStartOptions(startOpts); err != nil {
				return err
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
			if err := db.ValidatePostgresURL(dbCfg.PostgresURL); err != nil {
				return fmt.Errorf("invalid database configuration: %w", err)
			}
			ctx := cmd.Context()
			if ctx == nil {
				ctx = context.Background()
			}
			// Multi-instance deployments share a PostgreSQL database and a
			// files root across replicas; never inspect or migrate a legacy
			// SQLite file from the shared directory (#2969).
			if !multiInstance {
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
				granted, err := db.RepairSkippedAppGrants(ctx, dbCfg.PostgresURL)
				if err != nil {
					return fmt.Errorf("failed to repair app grants after the move to PostgreSQL: %w", err)
				}
				if granted > 0 {
					fmt.Printf("Granted every app to every account (%d grants): the move from SQLite left them with none\n", granted)
				}
			}
			if err := server.StartServer(nil, startOpts); err != nil {
				return fmt.Errorf("failed to start server: %w", err)
			}
			return nil
		},
	}

	cmd.Flags().BoolVar(&insecure, "insecure", false, "Disable TLS and serve over plain HTTP (for local development only). Also enabled via QUARK_INSECURE=true env var.")
	cmd.Flags().BoolVar(&multiInstance, "multi-instance", false, "Run in multi-instance mode behind a load balancer: serve plain HTTP and disable single-host features (remote access, USB storage, SSH, hostname, host restart). Also enabled via QUARK_MULTI_INSTANCE=true env var.")
	cmd.Flags().StringVar(&dataDir, "data-dir", "", "Absolute path of the directory Quark keeps its files, keys and working state in, empty or already Quark's. Also read from QUARK_DATA_DIR. The default depends on the user it runs as.")
	cmd.Flags().StringVar(&stateDir, "state-dir", "", "Absolute path of the directory for what belongs to this host alone, the self-signed certificate and the caches, when instances share a data directory. Also read from QUARK_STATE_DIR. The default is the data directory.")
	cmd.Flags().StringVar(&tlsCert, "tls-cert", "", "Serve this PEM certificate instead of a generated self-signed one; needs --tls-key. Reloaded when it changes on disk. Also read from QUARK_TLS_CERT.")
	cmd.Flags().StringVar(&tlsKey, "tls-key", "", "PEM private key for --tls-cert. Also read from QUARK_TLS_KEY.")

	return cmd
}
