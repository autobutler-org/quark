package db

import (
	"context"
	"testing"
)

func TestPostgresConnectionInfoRefusesNil(t *testing.T) {
	if _, err := PostgresConnectionInfo(context.Background(), nil); err == nil {
		t.Fatal("PostgresConnectionInfo(nil) = nil, want an error")
	}
}

func TestValidatePostgresURL(t *testing.T) {
	if err := ValidatePostgresURL("postgres://quark:secret@db.example:5432/quark?sslmode=require"); err != nil {
		t.Errorf("ValidatePostgresURL(valid) = %v, want nil", err)
	}
	for _, bad := range []string{
		"",
		"sqlite:///tmp/quark.db",
		"not://a valid url\x7f",
		"postgres://quark:secret@db.example:5432/",
	} {
		if err := ValidatePostgresURL(bad); err == nil {
			t.Errorf("ValidatePostgresURL(%q) = nil, want error", bad)
		}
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
			if got := MarshalStringList(tc.values); got != tc.want {
				t.Errorf("MarshalStringList(%q) = %s, want %s", tc.values, got, tc.want)
			}
		})
	}
}
