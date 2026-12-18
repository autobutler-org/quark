package db

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"

	"github.com/jackc/pgx/v5"
)

const (
	// DatabaseURLEnv is the environment variable holding the PostgreSQL
	// connection URL.
	DatabaseURLEnv = "QUARK_DATABASE_URL"
)

// Config holds the PostgreSQL database configuration the server opens.
// ConfigFromEnv is the single place that reads it from the environment.
type Config struct {
	// PostgresURL is the PostgreSQL connection URL. It carries the password, so
	// it is never logged or put in an error.
	PostgresURL string
}

// ConfigFromEnv reads DatabaseURLEnv and returns an actionable error when it is
// unset or empty.
func ConfigFromEnv() (Config, error) {
	url := strings.TrimSpace(os.Getenv(DatabaseURLEnv))
	if url == "" {
		return Config{}, fmt.Errorf(
			"%s is not set: set it to your PostgreSQL URL, for example postgres://user:password@host:5432/quark (for local development, run `make serve/postgres`)",
			DatabaseURLEnv)
	}
	return Config{PostgresURL: url}, nil
}

// ValidatePostgresURL checks that rawURL parses as a PostgreSQL connection URL
// with a non-empty host and database. It never quotes the raw URL back so any
// embedded password stays out of errors and logs.
func ValidatePostgresURL(rawURL string) error {
	cfg, err := pgx.ParseConfig(strings.TrimSpace(rawURL))
	if err != nil {
		return fmt.Errorf("%s is not a valid PostgreSQL connection URL: %w", DatabaseURLEnv, err)
	}
	if cfg.Host == "" || cfg.Database == "" {
		return fmt.Errorf("%s must name a PostgreSQL host and database", DatabaseURLEnv)
	}
	return nil
}

// MarshalStringList encodes a string slice as a JSON array for PostgreSQL
// queries that expand a list with jsonb_array_elements_text instead of
// pq.Array. Empty and nil slices both become "[]", which expands to zero rows.
func MarshalStringList(values []string) string {
	if len(values) == 0 {
		return "[]"
	}
	encoded, err := json.Marshal(values)
	if err != nil {
		return "[]"
	}
	return string(encoded)
}
