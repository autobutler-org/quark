package db

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/stdlib"
)

const (
	// postgresMaxOpenConns bounds how many requests may hold a PostgreSQL
	// connection at once. It stays well below PostgreSQL's default
	// max_connections (100) so an operator's psql and backups always have room.
	postgresMaxOpenConns = 16
	// postgresConnMaxIdleTime returns unused connections to the server so idle
	// backend processes are not held indefinitely.
	postgresConnMaxIdleTime = 5 * time.Minute
	// postgresConnMaxLifetime retires connections eventually so a failover or
	// DNS update is picked up without a restart.
	postgresConnMaxLifetime = 30 * time.Minute
	// postgresPingTimeout bounds the wait for the first answer at startup.
	postgresPingTimeout = 10 * time.Second
	// postgresMinVersionNum is the oldest server_version_num Quark starts on:
	// PostgreSQL 14.
	postgresMinVersionNum = 140000
)

// ConnectToDatabase reads QUARK_DATABASE_URL through ConfigFromEnv and opens
// the PostgreSQL database the server runs on.
func ConnectToDatabase() (*DatabaseSqlc, error) {
	config, err := ConfigFromEnv()
	if err != nil {
		return nil, err
	}
	return ConnectToPostgres(config.PostgresURL)
}

// ConnectToPostgres opens the PostgreSQL database at url, brings its schema up
// to this build's migrations, and returns it ready to serve.
//
// It never repairs or resets what it finds. A database that does not answer,
// or whose schema this build cannot carry forward, is an error that says what
// was found and what to do, and the database is left as it was.
func ConnectToPostgres(url string) (*DatabaseSqlc, error) {
	config, err := pgx.ParseConfig(url)
	if err != nil {
		// pgx blanks the password in what it quotes back.
		return nil, fmt.Errorf("%s is not a PostgreSQL connection URL: %w", DatabaseURLEnv, err)
	}
	// Pin session timezone to UTC so date arithmetic and TIMESTAMPTZ formatting
	// never depend on the server's or role's default.
	config.RuntimeParams["timezone"] = "UTC"

	if err := migratePostgres(*config); err != nil {
		return nil, err
	}

	sqlDB := openPostgresPool(*config)
	sqlDB.SetMaxOpenConns(postgresMaxOpenConns)
	sqlDB.SetMaxIdleConns(postgresMaxOpenConns)
	sqlDB.SetConnMaxIdleTime(postgresConnMaxIdleTime)
	sqlDB.SetConnMaxLifetime(postgresConnMaxLifetime)
	// Host, database and user only: the URL carries the password.
	slog.Info("connected to PostgreSQL",
		"address", net.JoinHostPort(config.Host, strconv.Itoa(int(config.Port))),
		"database", config.Database, "user", config.User)
	return &DatabaseSqlc{Db: sqlDB, Queries: NewQueries(sqlDB)}, nil
}

// openPostgresPool returns a pool on config whose connections hand back every
// TIMESTAMPTZ in UTC instead of the process's local zone.
func openPostgresPool(config pgx.ConnConfig) *sql.DB {
	return stdlib.OpenDB(config, stdlib.OptionAfterConnect(func(_ context.Context, conn *pgx.Conn) error {
		conn.TypeMap().RegisterType(&pgtype.Type{
			Name:  "timestamptz",
			OID:   pgtype.TimestamptzOID,
			Codec: &pgtype.TimestamptzCodec{ScanLocation: time.UTC},
		})
		return nil
	}))
}

// migratePostgres checks server reachability and durability settings, then runs
// all unapplied embedded PostgreSQL migrations under a session advisory lock.
func migratePostgres(config pgx.ConnConfig) (err error) {
	target := net.JoinHostPort(config.Host, strconv.Itoa(int(config.Port)))
	sqlDB := openPostgresPool(config)
	defer func() {
		err = errors.Join(err, sqlDB.Close())
	}()

	ctx, cancel := context.WithTimeout(context.Background(), postgresPingTimeout)
	defer cancel()
	if err := sqlDB.PingContext(ctx); err != nil {
		return fmt.Errorf(
			"no PostgreSQL answers at %s for database %q as user %q (%w). Check %s, and that the database is "+
				"running and reachable from here; for local development, run `make serve/postgres`",
			target, config.Database, config.User, err, DatabaseURLEnv)
	}

	var versionNum int
	var fsync, synchronousCommit string
	if err := sqlDB.QueryRowContext(ctx, `
		SELECT current_setting('server_version_num')::int, current_setting('fsync'), current_setting('synchronous_commit')`,
	).Scan(&versionNum, &fsync, &synchronousCommit); err != nil {
		return fmt.Errorf("failed to read the settings of the PostgreSQL database at %s: %w", target, err)
	}
	if err := checkPostgresDurability(versionNum, fsync, synchronousCommit); err != nil {
		return fmt.Errorf("the PostgreSQL database %q at %s, as user %q: %w. Nothing was changed",
			config.Database, target, config.User, err)
	}

	migrations, err := embeddedMigrations()
	if err != nil {
		return fmt.Errorf("failed to load embedded migrations: %w", err)
	}
	return runMigrations(context.Background(), sqlDB, config.Database, target, migrations)
}

// checkPostgresDurability refuses a server Quark cannot keep its promises on
// (docs/architecture/durability.md): one older than PostgreSQL 14, or one
// that can lose an acknowledged commit. Any synchronous_commit but off (on,
// local, remote_write, remote_apply) flushes the local WAL before the commit
// returns, so each of those is accepted.
func checkPostgresDurability(versionNum int, fsync, synchronousCommit string) error {
	switch {
	case versionNum < postgresMinVersionNum:
		return fmt.Errorf("the server is PostgreSQL %d.%d, and Quark needs PostgreSQL 14 or newer. Upgrade the server",
			versionNum/10000, versionNum%10000)
	case fsync == "off":
		return errors.New("the server runs with fsync = off, so a power cut or an OS crash can corrupt the " +
			"database. Set fsync = on in postgresql.conf; on a managed service it is on unless someone turned it off")
	case synchronousCommit == "off":
		return errors.New("the session runs with synchronous_commit = off, so a crash can lose a write Quark " +
			"already acknowledged. Run `ALTER ROLE <user> SET synchronous_commit = on`, or set it in postgresql.conf")
	}
	return nil
}
