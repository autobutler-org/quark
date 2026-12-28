// Package dbtest opens a real Quark PostgreSQL database for a test.
//
// Each test gets its own PostgreSQL database with the real embedded migration
// set applied, dropped when the test ends, so tests run against the exact
// schema, constraints, and triggers production runs with. The database is a copy
// of a template: running every migration for each test took most of the time of
// the backend tests (#5763).
package dbtest

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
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
	pool.SetMaxIdleConns(1)
	adminPools[rawURL] = pool
	return pool, nil
}

// NewDB returns a PostgreSQL database of the test's own with the real embedded
// migration set applied. The connection pool is closed and the database is
// dropped when the test ends.
func NewDB(t testing.TB) *db.DatabaseSqlc {
	t.Helper()
	database, err := db.ConnectToPostgres(MigratedURL(t))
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
// PostgreSQL database of the test's own, modeling two Quark instances sharing
// one database.
func NewDBPair(t testing.TB) (*db.DatabaseSqlc, *db.DatabaseSqlc) {
	t.Helper()
	u := MigratedURL(t)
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
// migrates it. The schemas of all tests are in one database. A test that only
// needs the migrated result uses NewDB or MigratedURL, which are faster.
func PostgresURL(t testing.TB) string {
	t.Helper()
	server, admin := testServer(t)
	schema := randomName()
	if _, err := admin.Exec("CREATE SCHEMA " + schema); err != nil {
		t.Fatalf("dbtest: create schema %s: %v", schema, err)
	}
	t.Cleanup(func() {
		if _, err := admin.Exec("DROP SCHEMA " + schema + " CASCADE"); err != nil {
			t.Errorf("dbtest: drop schema %s: %v", schema, err)
		}
	})
	query := server.Query()
	query.Set("search_path", schema)
	server.RawQuery = query.Encode()
	return server.String()
}

// MigratedURL returns the URL of a migrated database of the test's own, for a
// test that opens it itself, and drops the database when the test ends.
func MigratedURL(t testing.TB) string {
	t.Helper()
	server, admin := testServer(t)
	digest, err := db.MigrationsDigest()
	if err != nil {
		t.Fatalf("dbtest: read the migrations: %v", err)
	}
	name := randomName()
	if err := copyTemplate(server, admin, "quark_test_template_"+digest, name); err != nil {
		t.Fatalf("dbtest: copy the migrated template database: %v. The user in %s must be allowed to create databases",
			err, db.DatabaseURLEnv)
	}
	t.Cleanup(func() { dropDatabase(t, admin, name) })
	return databaseURL(server, name)
}

// cspell:ignore datistemplate

// templateLock is the advisory lock on the template databases. A test that
// copies one shares it, and a test that makes or drops one holds it alone.
const templateLock = 5761

// copyStrategyEnv names the way PostgreSQL copies the template. CI sets it to
// FILE_COPY, which is five times faster there: the server is in memory, and eight
// tests at once make a copy. On a disk it is slower than the server's own choice,
// because each copy waits for two checkpoints.
const copyStrategyEnv = "QUARK_TEST_COPY_STRATEGY"

// copyTemplate makes the database name a copy of template, and makes template
// first if the server does not have it.
func copyTemplate(server *url.URL, admin *sql.DB, template, name string) (err error) {
	ctx := context.Background()
	conn, err := admin.Conn(ctx)
	if err != nil {
		return err
	}
	defer func() {
		_, unlockErr := conn.ExecContext(ctx, "SELECT pg_advisory_unlock_all()")
		err = errors.Join(err, unlockErr, conn.Close())
	}()
	find := func(lock string) (found bool, err error) {
		if _, err := conn.ExecContext(ctx, "SELECT "+lock+"($1)", templateLock); err != nil {
			return false, err
		}
		err = conn.QueryRowContext(ctx,
			"SELECT EXISTS (SELECT FROM pg_database WHERE datname = $1 AND datistemplate)", template).Scan(&found)
		return found, err
	}

	found, err := find("pg_advisory_lock_shared")
	if err == nil && !found {
		// Let go of the shared lock first, or two tests here would wait for each other.
		if _, err := conn.ExecContext(ctx, "SELECT pg_advisory_unlock_all()"); err != nil {
			return err
		}
		if found, err = find("pg_advisory_lock"); err == nil && !found {
			err = makeTemplate(ctx, conn, server, template)
		}
	}
	if err != nil {
		return err
	}
	statement := "CREATE DATABASE " + name + " TEMPLATE " + template
	if strategy := os.Getenv(copyStrategyEnv); strategy != "" {
		statement += " STRATEGY " + strategy
	}
	_, err = conn.ExecContext(ctx, statement)
	return err
}

// makeTemplate makes the migrated database name and marks it as a template. The
// caller holds templateLock alone.
func makeTemplate(ctx context.Context, conn *sql.Conn, server *url.URL, name string) error {
	// Killed runs and older migrations leave databases behind, about 14 MB each.
	// Only a superuser can see their age, so for anyone else they stay.
	var old string
	_ = conn.QueryRowContext(ctx, `
		SELECT coalesce(string_agg(datname, ' '), '') FROM pg_database
		WHERE datname LIKE 'quark\_test\_%' AND
			(pg_stat_file('base/' || oid || '/PG_VERSION', true)).modification < now() - interval '1 day'`).Scan(&old)
	for _, database := range strings.Fields(old) {
		if _, err := conn.ExecContext(ctx, "ALTER DATABASE "+database+" WITH IS_TEMPLATE false"); err != nil {
			return err
		}
		if _, err := conn.ExecContext(ctx, "DROP DATABASE "+database+" WITH (FORCE)"); err != nil {
			return err
		}
	}
	// A killed run also leaves a template half made.
	if _, err := conn.ExecContext(ctx, "DROP DATABASE IF EXISTS "+name+" WITH (FORCE)"); err != nil {
		return err
	}

	if _, err := conn.ExecContext(ctx, "CREATE DATABASE "+name); err != nil {
		return err
	}
	database, err := db.ConnectToPostgres(databaseURL(server, name))
	if err != nil {
		return err
	}
	if err := database.Db.Close(); err != nil {
		return err
	}
	// PostgreSQL does not copy a database while anyone is connected to it.
	_, err = conn.ExecContext(ctx, "ALTER DATABASE "+name+" WITH IS_TEMPLATE true ALLOW_CONNECTIONS false")
	return err
}

func dropDatabase(t testing.TB, admin *sql.DB, name string) {
	t.Helper()
	// FORCE, because a test may leave a connection open.
	if _, err := admin.Exec("DROP DATABASE " + name + " WITH (FORCE)"); err != nil {
		t.Errorf("dbtest: drop database %s: %v", name, err)
	}
}

func databaseURL(server *url.URL, name string) string {
	u := *server
	u.Path = "/" + name
	return u.String()
}

func randomName() string {
	var suffix [8]byte
	_, _ = rand.Read(suffix[:])
	return "quark_test_" + hex.EncodeToString(suffix[:])
}

// testServer returns the URL of the PostgreSQL server the tests use and a pool
// of connections to it.
func testServer(t testing.TB) (*url.URL, *sql.DB) {
	t.Helper()
	rawURL := strings.TrimSpace(os.Getenv(db.DatabaseURLEnv))
	if rawURL == "" {
		rawURL = defaultPostgresURL
	}
	server, err := url.Parse(rawURL)
	if err != nil || server.Host == "" {
		t.Fatalf("%s is not a valid PostgreSQL URL (%v). Start PostgreSQL with `make serve/postgres` or set %s",
			db.DatabaseURLEnv, err, db.DatabaseURLEnv)
	}
	admin, err := sharedAdminPool(server.String())
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := admin.PingContext(ctx); err != nil {
		t.Fatalf("no PostgreSQL answers at %s (%v). Start PostgreSQL with `make serve/postgres` or set %s",
			server.Host, err, db.DatabaseURLEnv)
	}
	return server, admin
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
