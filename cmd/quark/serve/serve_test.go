package serve

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/util/storageutil"
)

func TestServeCmd_MultiInstanceRejectsTLSFlags(t *testing.T) {
	t.Setenv(MultiInstanceEnv, "")
	t.Setenv(SharedHostEnv, "")
	t.Setenv("QUARK_INSECURE", "")
	t.Setenv("QUARK_TLS_CERT", "")
	t.Setenv("QUARK_TLS_KEY", "")
	t.Setenv(db.DatabaseURLEnv, "")

	for _, tc := range []struct {
		name string
		args []string
		env  map[string]string
		want string
	}{
		{
			name: "flag with tls-cert and tls-key",
			args: []string{"--multi-instance", "--tls-cert", "/tmp/a.crt", "--tls-key", "/tmp/a.key"},
			want: "--multi-instance",
		},
		{
			name: "flag with tls-cert only",
			args: []string{"--multi-instance", "--tls-cert", "/tmp/a.crt"},
			want: "--multi-instance",
		},
		{
			name: "env var with tls-key",
			env:  map[string]string{MultiInstanceEnv: "true", "QUARK_TLS_KEY": "/tmp/a.key"},
			want: "--multi-instance",
		},
		{
			name: "invalid QUARK_MULTI_INSTANCE value",
			env:  map[string]string{MultiInstanceEnv: "not-a-bool"},
			want: MultiInstanceEnv,
		},
		{
			name: "invalid QUARK_SHARED_HOST value",
			env:  map[string]string{SharedHostEnv: "not-a-bool"},
			want: SharedHostEnv,
		},
		{
			name: "missing QUARK_DATABASE_URL in multi-instance mode",
			args: []string{"--multi-instance"},
			want: db.DatabaseURLEnv,
		},
		{
			name: "invalid QUARK_DATABASE_URL in multi-instance mode",
			args: []string{"--multi-instance"},
			env:  map[string]string{db.DatabaseURLEnv: "not://a valid url\x7f"},
			want: "invalid database configuration",
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			for k, v := range tc.env {
				t.Setenv(k, v)
			}
			cmd := Cmd()
			cmd.SetArgs(tc.args)
			cmd.SilenceUsage = true
			cmd.SilenceErrors = true
			err := cmd.Execute()
			if err == nil {
				t.Fatalf("Execute() = nil, want error containing %q", tc.want)
			}
			if !strings.Contains(err.Error(), tc.want) {
				t.Errorf("Execute() error = %q, want it to contain %q", err.Error(), tc.want)
			}
		})
	}
}

func TestServeCmd_MultiInstanceSkipsLegacySQLiteAutoMigration(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("QUARK_INSECURE", "")
	t.Setenv("QUARK_TLS_CERT", "")
	t.Setenv("QUARK_TLS_KEY", "")
	t.Setenv(MultiInstanceEnv, "true")
	// Point at an unreachable local port so ConnectToDatabase fails quickly
	// after the pre-serve SQLite migration check would have run.
	t.Setenv(db.DatabaseURLEnv, "postgres://quark:quark@127.0.0.1:1/quark?sslmode=disable&connect_timeout=1")

	// Plant a corrupt legacy quark.db under the data dir; if
	// AutoMigrateSQLiteToPostgres ran, it would fail with a SQLite migration
	// error or touch backup/receipt files.
	for _, rel := range []string{
		filepath.Join("quark", "data"),
		filepath.Join("Library", "Application Support", "Quark", "data"),
	} {
		dir := filepath.Join(home, rel)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, db.SQLiteDBFilename), []byte("not-a-sqlite-db"), 0o600); err != nil {
			t.Fatal(err)
		}
	}

	cmd := Cmd()
	cmd.SilenceUsage = true
	cmd.SilenceErrors = true
	err := cmd.Execute()
	if err == nil {
		t.Fatal("Execute() = nil, want PostgreSQL connection error")
	}
	if strings.Contains(err.Error(), "migrate SQLite") {
		t.Fatalf("multi-instance mode attempted SQLite auto-migration: %v", err)
	}
	if !strings.Contains(err.Error(), "failed to initialize dependencies") {
		t.Errorf("unexpected error = %v, want dependency/database connection error", err)
	}
}

// TestServeRefusesABadDataDir: a data directory Quark cannot use stops the
// server before it touches anything (#5626).
func TestServeRefusesABadDataDir(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv(storageutil.DataDirEnvVar, "")
	cmd := Cmd()
	cmd.SilenceUsage = true
	cmd.SilenceErrors = true
	cmd.SetArgs([]string{"--data-dir", "relative/data"})
	if err := cmd.Execute(); err == nil || !strings.Contains(err.Error(), "absolute path") {
		t.Errorf("Execute() with a relative --data-dir = %v, want a refusal", err)
	}
}
