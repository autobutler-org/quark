// Package movetopostgres is the quark move-to-postgres subcommand, which copies an install's SQLite database
// into an empty PostgreSQL one through db.MoveToPostgres (#2962, #4608).
package movetopostgres

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/storageutil"

	"github.com/spf13/cobra"
)

func Cmd() *cobra.Command {
	var databaseURL, sqlitePath string
	cmd := &cobra.Command{
		Use:   "move-to-postgres",
		Short: "Copy this install's SQLite database into an empty PostgreSQL database",
		Long: `move-to-postgres copies every table of the SQLite database into an empty PostgreSQL database, in one
transaction, and verifies both row counts and deterministic SHA-256 table checksums before committing.

Stop the service first (sudo systemctl stop quark) and run this as the user it runs as
(sudo -u quark quark move-to-postgres ...), so the default --sqlite is its database. Rows written while
the copy runs would not be moved.

The SQLite file is opened read-only and never changed, and legacy SQLite schemas are migrated dynamically
by column intersection. A failed, mismatched, or interrupted run leaves nothing in PostgreSQL, and running
it again is safe. On boot, quark serve also performs this migration automatically when quark.db is present
and archives quark.db once verified.`,
		Example: `  sudo systemctl stop quark
  sudo -u quark quark move-to-postgres --database-url 'postgres://quark:secret@db.example:5432/quark'`,
		Args:         cobra.NoArgs,
		SilenceUsage: true,
		RunE: func(cmd *cobra.Command, args []string) error {
			if databaseURL == "" {
				databaseURL = os.Getenv(db.DatabaseURLEnv)
			}
			if databaseURL == "" {
				_ = cmd.Usage()
				return errors.New("no PostgreSQL database to move to: pass --database-url postgres://user:password@host:5432/quark, or set " + db.DatabaseURLEnv)
			}
			fmt.Printf("Moving %s to PostgreSQL. This keeps the SQLite file as it is.\n", sqlitePath)
			result, err := db.MoveToPostgres(cmd.Context(), db.MoveToPostgresParams{
				SQLitePath:    sqlitePath,
				PostgresURL:   databaseURL,
				RecordReceipt: true,
			})
			if err != nil {
				return fmt.Errorf("%w\nThe install still runs on SQLite, unchanged", err)
			}
			printSummary(os.Stdout, result)
			fmt.Printf(`
Next, ensure the service has its PostgreSQL URL configured. Run sudo systemctl edit quark, add

  [Service]
  Environment="%s=<the URL you passed>"

and start it with sudo systemctl start quark.
`, db.DatabaseURLEnv)
			return nil
		},
	}
	// The default is read in RunE, not given here: the help would print it, password and all.
	cmd.Flags().StringVar(&databaseURL, "database-url", "",
		"the empty PostgreSQL database to fill (default $"+db.DatabaseURLEnv+")")
	cmd.Flags().StringVar(&sqlitePath, "sqlite", filepath.Join(storageutil.GetDataDir(), "quark.db"),
		"the install's SQLite database")
	return cmd
}

// printSummary prints each table's row count, verified SHA-256 checksum prefix,
// and what the verification proves: copied tables match SQLite in both row
// count and canonical checksum, rebuilt tables were left empty on purpose, and
// tables absent from a legacy SQLite schema kept PostgreSQL defaults or were
// filled for the copied accounts, and copied tables a legacy schema predates a
// migration's update of were updated as that migration does.
func printSummary(w io.Writer, result db.MoveToPostgresResult) {
	var total int64
	var copied int
	var rebuilt []string
	var skipped []string
	var backfilled []string
	var upgraded []string
	for _, table := range result.Tables {
		switch {
		case table.Rebuilt:
			_, _ = fmt.Fprintf(w, "  %-28s %8d  [rebuilt on startup]\n", table.Table, table.Rows)
			rebuilt = append(rebuilt, table.Table)
		case table.Skipped:
			_, _ = fmt.Fprintf(w, "  %-28s %8d  [not in legacy SQLite]\n", table.Table, table.Rows)
			skipped = append(skipped, table.Table)
		case table.Backfilled:
			_, _ = fmt.Fprintf(w, "  %-28s %8d  [filled for the copied accounts]\n", table.Table, table.Rows)
			backfilled = append(backfilled, table.Table)
		default:
			sum := table.Checksum
			if len(sum) > 12 {
				sum = sum[:12]
			}
			line := fmt.Sprintf("  %-28s %8d", table.Table, table.Rows)
			if sum != "" {
				line += "  sha256:" + sum
			}
			if len(table.Upgraded) > 0 {
				line += "  [then updated by " + strings.Join(table.Upgraded, ", ") + "]"
				upgraded = append(upgraded, fmt.Sprintf("%s was copied and verified, then updated by %s as on an upgrade, "+
					"because the legacy SQLite database is older.", table.Table, strings.Join(table.Upgraded, " and ")))
			}
			_, _ = fmt.Fprintln(w, line)
			total += table.Rows
			copied++
		}
	}
	_, _ = fmt.Fprintf(w, "Moved %d rows in %d tables in %s; every copied table matches its row count and SHA-256 checksum in SQLite.\n",
		total, copied, result.Elapsed.Round(time.Millisecond))
	if len(rebuilt) > 0 {
		_, _ = fmt.Fprintf(w, "%s was left empty, not copied: the server rebuilds it from the files when it starts.\n",
			strings.Join(rebuilt, ", "))
	}
	if len(skipped) > 0 {
		_, _ = fmt.Fprintf(w, "%s did not exist in the legacy SQLite database and used PostgreSQL defaults.\n",
			strings.Join(skipped, ", "))
	}
	if len(backfilled) > 0 {
		_, _ = fmt.Fprintf(w, "%s did not exist in the legacy SQLite database and was filled for the copied accounts, "+
			"as its migration fills it on an upgrade.\n", strings.Join(backfilled, ", "))
	}
	for _, line := range upgraded {
		_, _ = fmt.Fprintln(w, line)
	}
}
