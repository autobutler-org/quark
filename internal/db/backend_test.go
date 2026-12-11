package db

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"
)

func TestPostgresConnectionInfoRefusesSQLite(t *testing.T) {
	sqlDB, err := sql.Open("sqlite", DSN(filepath.Join(t.TempDir(), "quark.db")))
	if err != nil {
		t.Fatal(err)
	}
	defer sqlDB.Close()

	if _, err := PostgresConnectionInfo(context.Background(), sqlDB); err == nil {
		t.Fatal("PostgresConnectionInfo on SQLite = nil, want an error")
	}
	if _, err := PostgresConnectionInfo(context.Background(), nil); err == nil {
		t.Fatal("PostgresConnectionInfo(nil) = nil, want an error")
	}
}

func TestMarshalStringList(t *testing.T) {
	tests := []struct {
		name   string
		values []string
		want   string
	}{
		{name: "nil", values: nil, want: "[]"},
		{name: "empty", values: []string{}, want: "[]"},
		{name: "single", values: []string{"scan"}, want: `["scan"]`},
		{name: "multiple", values: []string{"scan", "backup"}, want: `["scan","backup"]`},
		{name: "special characters", values: []string{`a"b`, `c\d`, "e,f"}, want: `["a\"b","c\\d","e,f"]`},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := marshalStringList(tc.values); got != tc.want {
				t.Errorf("marshalStringList(%q) = %s, want %s", tc.values, got, tc.want)
			}
		})
	}
}
