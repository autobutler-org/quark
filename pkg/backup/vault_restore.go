package backup

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"maps"
	"slices"
	"strings"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/internal/vault"
)

// importPostgresVault stages vault_keys, vault_items, and users from the
// canonical PostgreSQL backup into an ephemeral schema, validates invariants
// before writing to live tables, and commits the restore in one transaction
// (#4002).
func importPostgresVault(ctx context.Context, liveDB *sql.DB, backupDir string) (VaultImportResult, error) {
	dumpPath, err := checkPostgresDumpExists(backupDir)
	if err != nil {
		return VaultImportResult{}, err
	}
	pgRestoreBin, err := pgRunner.lookPath("pg_restore")
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("%w: install postgresql-client so pg_restore is available: %v", ErrPostgresToolsNotFound, err)
	}
	if _, err := pgRunner.lookPath("psql"); err != nil {
		return VaultImportResult{}, fmt.Errorf("%w: install postgresql-client so psql is available: %v", ErrPostgresToolsNotFound, err)
	}

	var occupied bool
	if err := liveDB.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM vault_items)`).Scan(&occupied); err != nil {
		return VaultImportResult{}, fmt.Errorf("check live vault items: %w", err)
	}
	if occupied {
		return VaultImportResult{}, ErrVaultNotEmpty
	}

	info, err := pgRunner.connInfo(ctx, liveDB)
	if err != nil {
		return VaultImportResult{}, err
	}
	liveSchema := info.Schema
	if liveSchema == "" {
		liveSchema = "public"
	}

	dumpSchema, err := inspectPostgresDumpSchema(ctx, pgRestoreBin, dumpPath)
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("inspect %s: %w", backupPostgresFilename, err)
	}
	if dumpSchema == "" {
		return VaultImportResult{}, nil
	}

	unlock, err := lockStagedRestore(ctx, liveDB)
	if err != nil {
		return VaultImportResult{}, err
	}
	defer unlock()
	var suffix [8]byte
	if _, err := rand.Read(suffix[:]); err != nil {
		return VaultImportResult{}, fmt.Errorf("generate staging schema name: %w", err)
	}
	stageSchema := "quark_vault_restore_" + hex.EncodeToString(suffix[:])
	quotedStage := quotePGIdent(stageSchema)
	quotedLive := quotePGIdent(liveSchema)

	if _, err := liveDB.ExecContext(ctx, `CREATE SCHEMA `+quotedStage); err != nil {
		return VaultImportResult{}, fmt.Errorf("create vault restore staging schema: %w", err)
	}
	defer func() {
		_, _ = liveDB.ExecContext(context.WithoutCancel(ctx), `DROP SCHEMA IF EXISTS `+quotedStage+` CASCADE`)
	}()

	stageTables := []string{"users", "vault_keys", "vault_items"}
	for _, table := range stageTables {
		qTable := quotePGIdent(table)
		// INCLUDING DEFAULTS ensures columns added by newer migrations (such as
		// vault_keys.manifest_counter DEFAULT 0) populate cleanly when staging
		// a pre-migration dump whose COPY column list omits them (#3703).
		stmt := fmt.Sprintf(`CREATE TABLE %s.%s (LIKE %s.%s INCLUDING DEFAULTS)`, quotedStage, qTable, quotedLive, qTable)
		if _, err := liveDB.ExecContext(ctx, stmt); err != nil {
			return VaultImportResult{}, fmt.Errorf("create staging table %s: %w", table, err)
		}
	}

	if err := runPostgresRewrittenRestore(ctx, pgRestoreBin, info, dumpPath, dumpSchema, stageSchema, stageTables); err != nil {
		return VaultImportResult{}, err
	}

	return applyStagedVaultRestore(ctx, liveDB, quotedLive, quotedStage)
}

func applyStagedVaultRestore(ctx context.Context, liveDB *sql.DB, quotedLive, quotedStage string) (VaultImportResult, error) {
	tx, err := liveDB.BeginTx(ctx, nil)
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("begin vault restore transaction: %w", err)
	}
	defer tx.Rollback()

	liveTable := func(name string) string { return quotedLive + "." + quotePGIdent(name) }
	stageTable := func(name string) string { return quotedStage + "." + quotePGIdent(name) }

	liveUsers := liveTable("users")
	liveKeys := liveTable("vault_keys")
	liveItems := liveTable("vault_items")
	stageUsers := stageTable("users")
	stageKeys := stageTable("vault_keys")
	stageItems := stageTable("vault_items")

	if err := lockRestoreTables(ctx, tx, quotedLive, append([]string{"users"}, vaultTables...)); err != nil {
		return VaultImportResult{}, err
	}
	var occupied bool
	if err := tx.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM `+liveItems+`)`).Scan(&occupied); err != nil {
		return VaultImportResult{}, fmt.Errorf("check live vault items: %w", err)
	}
	if occupied {
		return VaultImportResult{}, ErrVaultNotEmpty
	}

	// Refuse any account that appears in either backup vault table when that
	// account already owns a live vault key (#4002). Check this before the
	// backup-completeness check so items-only tampering against an existing live
	// vault key still surfaces ErrVaultKeyExists.
	keyed, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
		SELECT DISTINCT u.username
		FROM (
			SELECT user_id FROM %s
			UNION
			SELECT user_id FROM %s
		) AS b
		%s
		JOIN %s AS k ON k.user_id = u.id
		ORDER BY u.username`,
		stageKeys, stageItems, joinLiveUserSQL("JOIN", "b", stageUsers, liveUsers), liveKeys))
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("check existing live vault keys: %w", err)
	}
	if len(keyed) > 0 {
		return VaultImportResult{}, fmt.Errorf("%w (%s)", ErrVaultKeyExists, strings.Join(keyed, ", "))
	}

	// Refuse backups carrying vault items for an account whose key row is absent
	// from the backup: a valid export writes both tables atomically (#4002).
	keyless, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
		SELECT DISTINCT COALESCE(su.username, 'user#' || i.user_id::text)
		FROM %s AS i
		LEFT JOIN %s AS su ON su.id = i.user_id
		WHERE NOT EXISTS (
			SELECT 1 FROM %s AS k WHERE k.user_id = i.user_id
		)
		ORDER BY 1`,
		stageItems, stageUsers, stageKeys))
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("check backup vault item keys: %w", err)
	}
	if len(keyless) > 0 {
		return VaultImportResult{}, fmt.Errorf("%w (%s)", ErrVaultBackupInvalid, strings.Join(keyless, ", "))
	}

	// Refuse a key or item the app would refuse from a client (#5151).
	invalid, err := invalidStagedVaultAccounts(ctx, tx, stageKeys, stageItems, stageUsers)
	if err != nil {
		return VaultImportResult{}, err
	}
	if len(invalid) > 0 {
		return VaultImportResult{}, fmt.Errorf("%w (%s)", ErrVaultBackupInvalid, strings.Join(invalid, ", "))
	}

	// Refuse a backup vault whose account does not exist on this Quark (#3614).
	missing, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
		SELECT DISTINCT COALESCE(su.username, 'user#' || b.user_id::text)
		FROM (
			SELECT user_id FROM %s
			UNION
			SELECT user_id FROM %s
		) AS b
		%s
		WHERE u.id IS NULL
		ORDER BY 1`,
		stageKeys, stageItems, joinLiveUserSQL("LEFT JOIN", "b", stageUsers, liveUsers)))
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("check missing vault accounts: %w", err)
	}
	if len(missing) > 0 {
		return VaultImportResult{}, fmt.Errorf("%w (%s)", ErrVaultAccountMissing, strings.Join(missing, ", "))
	}

	keyRes, err := tx.ExecContext(ctx, fmt.Sprintf(`
		INSERT INTO %s (user_id, wrapped_by_password, salt_pw,
			wrapped_by_phrase, salt_rp, kdf_params, manifest, manifest_counter,
			created_at, updated_at)
		SELECT u.id, k.wrapped_by_password, k.salt_pw,
			k.wrapped_by_phrase, k.salt_rp, k.kdf_params, k.manifest,
			k.manifest_counter, k.created_at, k.updated_at
		FROM %s AS k
		%s`,
		liveKeys, stageKeys, joinLiveUserSQL("JOIN", "k", stageUsers, liveUsers)))
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("restore vault keys: %w", err)
	}
	accountsCount, err := keyRes.RowsAffected()
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("count restored vault keys: %w", err)
	}

	itemRes, err := tx.ExecContext(ctx, fmt.Sprintf(`
		INSERT INTO %s (id, user_id, ciphertext, nonce, format_version, created_at, updated_at)
		SELECT i.id, u.id, i.ciphertext, i.nonce, i.format_version, i.created_at, i.updated_at
		FROM %s AS i
		%s`,
		liveItems, stageItems, joinLiveUserSQL("JOIN", "i", stageUsers, liveUsers)))
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("restore vault items: %w", err)
	}
	itemsCount, err := itemRes.RowsAffected()
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("count restored vault items: %w", err)
	}

	names, ids, backupPassword, err := readRestoredVaultAccountMetadata(ctx, tx, stageKeys, stageUsers, liveUsers, liveKeys)
	if err != nil {
		return VaultImportResult{}, err
	}
	unmatched, err := queryStringsTx(ctx, tx, fmt.Sprintf(`
		SELECT su.username
		FROM %s AS su
		WHERE NOT EXISTS (SELECT 1 FROM %s AS u WHERE u.username = su.username)
		ORDER BY su.username`,
		stageUsers, liveUsers))
	if err != nil {
		return VaultImportResult{}, fmt.Errorf("list unmatched backup accounts: %w", err)
	}

	if err := db.AdvancePostgresIdentities(ctx, tx, vaultTables); err != nil {
		return VaultImportResult{}, err
	}
	if err := tx.Commit(); err != nil {
		return VaultImportResult{}, fmt.Errorf("commit vault restore: %w", err)
	}

	return VaultImportResult{
		Accounts:               int(accountsCount),
		Items:                  int(itemsCount),
		UnmatchedUsers:         unmatched,
		BackupPasswordAccounts: backupPassword,
		RestoredAccounts:       names,
		RestoredUserIDs:        ids,
	}, nil
}

func joinLiveUserSQL(joinKind, alias, stageUsers, liveUsers string) string {
	return fmt.Sprintf(`
		LEFT JOIN %s AS su ON su.id = %s.user_id
		%s %s AS u
			ON (su.username IS NOT NULL AND u.username = su.username)
			OR (su.username IS NULL AND u.id = %s.user_id)`,
		stageUsers, alias, joinKind, liveUsers, alias)
}

func readRestoredVaultAccountMetadata(
	ctx context.Context,
	tx *sql.Tx,
	stageKeys, stageUsers, liveUsers, liveKeys string,
) (names []string, ids []int64, backupPassword []string, err error) {
	rows, err := tx.QueryContext(ctx, fmt.Sprintf(`
		SELECT DISTINCT u.id, u.username, k.salt_pw, u.auth_salt
		FROM %s AS bk
		%s
		JOIN %s AS k ON k.user_id = u.id
		ORDER BY u.username`,
		stageKeys, joinLiveUserSQL("JOIN", "bk", stageUsers, liveUsers), liveKeys))
	if err != nil {
		return nil, nil, nil, fmt.Errorf("list restored vault accounts: %w", err)
	}
	defer rows.Close()
	for rows.Next() {
		var id int64
		var name, authSalt string
		var saltPw []byte
		if err := rows.Scan(&id, &name, &saltPw, &authSalt); err != nil {
			return nil, nil, nil, fmt.Errorf("scan restored vault account: %w", err)
		}
		names = append(names, name)
		ids = append(ids, id)
		if base64.StdEncoding.EncodeToString(saltPw) != authSalt {
			backupPassword = append(backupPassword, name)
		}
	}
	if err := rows.Err(); err != nil {
		return nil, nil, nil, err
	}
	return names, ids, backupPassword, nil
}

// invalidStagedVaultAccounts runs the app's own vault.ValidateKey and
// vault.ValidateItem over the staged backup rows, with the item size bound of
// a client request, and returns the accounts with a refused row, sorted.
func invalidStagedVaultAccounts(ctx context.Context, tx *sql.Tx, stageKeys, stageItems, stageUsers string) ([]string, error) {
	invalid := map[string]bool{}
	scan := func(query string, check func(*sql.Rows) (string, bool, error)) error {
		rows, err := tx.QueryContext(ctx, query)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			name, bad, err := check(rows)
			if err != nil {
				return err
			}
			if bad {
				invalid[name] = true
			}
		}
		return rows.Err()
	}
	owner := func(alias string) string {
		return fmt.Sprintf(`COALESCE(su.username, 'user#' || %s.user_id::text)`, alias)
	}

	err := scan(fmt.Sprintf(`
		SELECT %s, k.wrapped_by_password, k.salt_pw, k.wrapped_by_phrase, k.salt_rp, k.kdf_params,
			octet_length(k.manifest) > %d,
			CASE WHEN octet_length(k.manifest) > %d THEN NULL ELSE k.manifest END,
			k.manifest_counter
		FROM %s AS k LEFT JOIN %s AS su ON su.id = k.user_id`,
		owner("k"), vault.MaxManifestBytes, vault.MaxManifestBytes, stageKeys, stageUsers),
		func(rows *sql.Rows) (string, bool, error) {
			var name, kdf string
			var key vault.Key
			var manifestOversized sql.NullBool
			var manifest []byte
			var manifestCounter int64
			if err := rows.Scan(
				&name,
				&key.WrappedByPassword,
				&key.SaltPw,
				&key.WrappedByPhrase,
				&key.SaltRp,
				&kdf,
				&manifestOversized,
				&manifest,
				&manifestCounter,
			); err != nil {
				return "", false, err
			}
			key.KdfParams = json.RawMessage(kdf)
			badManifest := manifestOversized.Bool ||
				manifestCounter < 0 ||
				(len(manifest) == 0) != (manifestCounter == 0)
			return name, vault.ValidateKey(key) != nil || badManifest, nil
		})
	if err != nil {
		return nil, fmt.Errorf("check backup vault keys: %w", err)
	}

	// Items are read one row at a time; a client's item is at most
	// vault.MaxItemRequestBytes, so one larger than that is refused unread.
	err = scan(fmt.Sprintf(`
		SELECT %s, octet_length(i.ciphertext) > %d,
			CASE WHEN octet_length(i.ciphertext) > %d THEN NULL ELSE i.ciphertext END,
			i.nonce, i.format_version
		FROM %s AS i LEFT JOIN %s AS su ON su.id = i.user_id`,
		owner("i"), vault.MaxItemRequestBytes, vault.MaxItemRequestBytes, stageItems, stageUsers),
		func(rows *sql.Rows) (string, bool, error) {
			var name string
			var oversized bool
			var item vault.ItemFields
			if err := rows.Scan(&name, &oversized, &item.Ciphertext, &item.Nonce, &item.FormatVersion); err != nil {
				return "", false, err
			}
			return name, oversized || vault.ValidateItem(item) != nil, nil
		})
	if err != nil {
		return nil, fmt.Errorf("check backup vault items: %w", err)
	}
	return slices.Sorted(maps.Keys(invalid)), nil
}

func queryStringsTx(ctx context.Context, tx *sql.Tx, query string) ([]string, error) {
	rows, err := tx.QueryContext(ctx, query)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var s string
		if err := rows.Scan(&s); err != nil {
			return nil, err
		}
		out = append(out, s)
	}
	return out, rows.Err()
}
