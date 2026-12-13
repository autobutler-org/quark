// Package dbtest opens a real Quark PostgreSQL database for a test.
//
// Each test gets its own isolated PostgreSQL schema with the real embedded
// migration set applied, dropped when the test ends, so tests run against the
// exact schema, constraints, and triggers production runs with.
package dbtest

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"net/url"
	"os"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	// Registers the "pgx" driver PostgresURL makes its schema with.
	_ "github.com/jackc/pgx/v5/stdlib"
	"golang.org/x/crypto/bcrypt"

	"github.com/autobutler-org/quark/internal/db"
)

// defaultPostgresURL is the local development PostgreSQL started by
// `make serve/postgres` (compose.yaml).
const defaultPostgresURL = "postgres://quark:quark@127.0.0.1:5432/quark?sslmode=disable"

const (
	// testMaxOpenConns bounds each test's connection pool so concurrent
	// package test binaries stay well below PostgreSQL's max_connections.
	testMaxOpenConns = 4
	testMaxIdleConns = 1
)

var (
	adminPoolsMu sync.Mutex
	adminPools   = map[string]*sql.DB{}
)

func sharedAdminPool(rawURL string) (*sql.DB, error) {
	adminPoolsMu.Lock()
	defer adminPoolsMu.Unlock()
	if pool, ok := adminPools[rawURL]; ok {
		return pool, nil
	}
	pool, err := sql.Open("pgx", rawURL)
	if err != nil {
		return nil, err
	}
	pool.SetMaxOpenConns(2)
	pool.SetMaxIdleConns(0)
	adminPools[rawURL] = pool
	return pool, nil
}

// NewDB returns a PostgreSQL database in an isolated per-test schema with the
// real embedded migration set applied. The connection pool is closed and the
// schema is dropped when the test ends.
func NewDB(t testing.TB) *db.DatabaseSqlc {
	t.Helper()
	database, err := db.ConnectToPostgres(PostgresURL(t))
	if err != nil {
		t.Fatalf("dbtest: connect to PostgreSQL: %v", err)
	}
	database.Db.SetMaxOpenConns(testMaxOpenConns)
	database.Db.SetMaxIdleConns(testMaxIdleConns)
	t.Cleanup(func() {
		database.Db.Close()
	})
	return database
}

// NewDBPair returns two independent connection pools pointed at the same
// isolated per-test PostgreSQL schema, modeling two Quark instances sharing one
// database.
func NewDBPair(t testing.TB) (*db.DatabaseSqlc, *db.DatabaseSqlc) {
	t.Helper()
	u := PostgresURL(t)
	first, err := db.ConnectToPostgres(u)
	if err != nil {
		t.Fatalf("dbtest: connect first PostgreSQL pool: %v", err)
	}
	first.Db.SetMaxOpenConns(testMaxOpenConns)
	first.Db.SetMaxIdleConns(testMaxIdleConns)
	t.Cleanup(func() { first.Db.Close() })
	second, err := db.ConnectToPostgres(u)
	if err != nil {
		t.Fatalf("dbtest: connect second PostgreSQL pool: %v", err)
	}
	second.Db.SetMaxOpenConns(testMaxOpenConns)
	second.Db.SetMaxIdleConns(testMaxIdleConns)
	t.Cleanup(func() { second.Db.Close() })
	return first, second
}

// PostgresURL returns the URL of an empty PostgreSQL schema of the test's own
// (on QUARK_DATABASE_URL, or the default local dev PostgreSQL when unset), and
// drops the schema when the test ends. Open it with db.ConnectToPostgres, which
// migrates it.
func PostgresURL(t testing.TB) string {
	t.Helper()
	rawURL := strings.TrimSpace(os.Getenv(db.DatabaseURLEnv))
	if rawURL == "" {
		rawURL = defaultPostgresURL
	}
	databaseURL, err := url.Parse(rawURL)
	if err != nil || databaseURL.Host == "" {
		t.Fatalf("%s is not a valid PostgreSQL URL (%v). Start PostgreSQL with `make serve/postgres` or set %s",
			db.DatabaseURLEnv, err, db.DatabaseURLEnv)
	}
	admin, err := sharedAdminPool(databaseURL.String())
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := admin.PingContext(ctx); err != nil {
		t.Fatalf("no PostgreSQL answers at %s (%v). Start PostgreSQL with `make serve/postgres` or set %s",
			databaseURL.Host, err, db.DatabaseURLEnv)
	}

	var suffix [8]byte
	_, _ = rand.Read(suffix[:])
	schema := "quark_test_" + hex.EncodeToString(suffix[:])
	if _, err := admin.Exec("CREATE SCHEMA " + schema); err != nil {
		t.Fatalf("dbtest: create schema %s: %v", schema, err)
	}
	t.Cleanup(func() {
		if _, err := admin.Exec("DROP SCHEMA " + schema + " CASCADE"); err != nil {
			t.Errorf("dbtest: drop schema %s: %v", schema, err)
		}
	})
	query := databaseURL.Query()
	query.Set("search_path", schema)
	databaseURL.RawQuery = query.Encode()
	return databaseURL.String()
}

// AuthKey is the auth key a test's account signs in with in place of secret
// (#2430): the standard base64 of SHA-256(secret), 32 bytes like the key a
// client derives. It is not the client's derivation, only a stable stand-in,
// so two different secrets give two different keys.
func AuthKey(secret string) string {
	sum := sha256.Sum256([]byte(secret))
	return base64.StdEncoding.EncodeToString(sum[:])
}

// BcryptHash is the bcrypt hash of secret, for seeding a row no code writes
// any more: the password or recovery phrase hash of an account from before
// auth keys (#2430), or a key hash from before keys took SHA-256 (#2765). It
// hashes at bcrypt.MinCost, since cost 12 (~250ms a hash) made the auth
// suites take most of a minute each (#2456).
func BcryptHash(t *testing.T, secret string) string {
	t.Helper()
	hash, err := bcrypt.GenerateFromPassword([]byte(secret), bcrypt.MinCost)
	if err != nil {
		t.Fatalf("dbtest: bcrypt: %v", err)
	}
	return string(hash)
}

// HideTable renames table out from under its queries and returns the function
// that puts it back with every row it held. It is how a test gets a real
// query error from one table while the rest of the schema keeps answering,
// and then shows that nothing was lost once the database answers again.
func HideTable(t *testing.T, sqlDB *sql.DB, table string) (restore func()) {
	t.Helper()
	if _, err := sqlDB.Exec("ALTER TABLE " + table + " RENAME TO " + table + "_hidden"); err != nil {
		t.Fatalf("dbtest: hide %s: %v", table, err)
	}
	return func() {
		t.Helper()
		if _, err := sqlDB.Exec("ALTER TABLE " + table + "_hidden RENAME TO " + table); err != nil {
			t.Fatalf("dbtest: restore %s: %v", table, err)
		}
	}
}

// RefuseWrite installs a BEFORE trigger on table that aborts matching writes
// with msg, and returns a function that removes the trigger. event is a
// PostgreSQL trigger event such as "INSERT", "UPDATE", or
// "UPDATE OF auth_key_hash". when, when non-empty, is a boolean condition
// without outer parentheses such as "NEW.user_id IS NOT NULL".
func RefuseWrite(t testing.TB, sqlDB *sql.DB, name, event, table, when, msg string) (drop func()) {
	t.Helper()
	return installTrigger(t, sqlDB, name, event, table, when, fmt.Sprintf("RAISE EXCEPTION '%s';", strings.ReplaceAll(msg, "'", "''")))
}

// IgnoreWrite installs a BEFORE trigger on table that silently skips matching
// row writes (returning NULL), modeling a lost concurrent update race, and
// returns a function that removes the trigger.
func IgnoreWrite(t testing.TB, sqlDB *sql.DB, name, event, table, when string) (drop func()) {
	t.Helper()
	return installTrigger(t, sqlDB, name, event, table, when, "RETURN NULL;")
}

func installTrigger(t testing.TB, sqlDB *sql.DB, name, event, table, when, body string) func() {
	t.Helper()
	fn := name + "_fn"
	createFn := fmt.Sprintf("CREATE OR REPLACE FUNCTION %s() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN %s END; $$", fn, body)
	if _, err := sqlDB.Exec(createFn); err != nil {
		t.Fatalf("dbtest: create trigger function %s: %v", fn, err)
	}
	whenClause := ""
	if when != "" {
		whenClause = " WHEN (" + when + ")"
	}
	createTrig := fmt.Sprintf("CREATE TRIGGER %s BEFORE %s ON %s FOR EACH ROW%s EXECUTE FUNCTION %s()", name, event, table, whenClause, fn)
	if _, err := sqlDB.Exec(createTrig); err != nil {
		t.Fatalf("dbtest: create trigger %s: %v", name, err)
	}
	return func() {
		t.Helper()
		if _, err := sqlDB.Exec(fmt.Sprintf("DROP TRIGGER %s ON %s", name, table)); err != nil {
			t.Fatalf("dbtest: drop trigger %s: %v", name, err)
		}
		if _, err := sqlDB.Exec(fmt.Sprintf("DROP FUNCTION %s()", fn)); err != nil {
			t.Fatalf("dbtest: drop trigger function %s: %v", fn, err)
		}
	}
}

// SaltSecret stands in for the install's salt secret, which settingsutil keeps
// in the settings table, so an account a test makes with an auth key gets the same
// salt on every run.
func SaltSecret() ([]byte, error) {
	return []byte("dbtest salt secret, 32 bytes...."), nil
}

// generatedQuery matches one statement constant in a file sqlc generated.
var generatedQuery = regexp.MustCompile("(?s)const \\w+ = `-- name: (\\w+) :\\w+\n(.*?)`")

// PrepareAll prepares every statement in the source of a file sqlc generated,
// and returns how many it found and one line per statement PostgreSQL rejected.
func PrepareAll(database *sql.DB, source string) (checked int, failures []string) {
	for _, match := range generatedQuery.FindAllStringSubmatch(source, -1) {
		checked++
		stmt, err := database.Prepare(match[2])
		if err != nil {
			failures = append(failures, fmt.Sprintf("%s: %v", match[1], err))
			continue
		}
		_ = stmt.Close()
	}
	return checked, failures
}
