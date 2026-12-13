package db

import (
	"context"
	"database/sql"
	"encoding/base64"
	"fmt"
	"maps"
	"slices"
	"strconv"
	"strings"

	"github.com/jackc/pgx/v5"
)

// SQLiteVaultKeyRow carries a vault_keys row read from a canonical SQLite dump
// for caller-side validation before restoring.
type SQLiteVaultKeyRow struct {
	Username          string
	WrappedByPassword []byte
	SaltPw            []byte
	WrappedByPhrase   []byte
	SaltRp            []byte
	KdfParams         string
}

// SQLiteVaultItemRow carries a vault_items row read from a canonical SQLite
// dump for caller-side validation before restoring.
type SQLiteVaultItemRow struct {
	Username      string
	Ciphertext    []byte
	Nonce         []byte
	FormatVersion int64
}

// RestoreSQLiteVaultParams configures [RestoreVaultFromSQLiteDump].
type RestoreSQLiteVaultParams struct {
	DumpPath           string
	MaxCiphertextBytes int
	ValidateKey        func(SQLiteVaultKeyRow) error
	ValidateItem       func(SQLiteVaultItemRow) error
	ErrNotEmpty        error
	ErrAccountMissing  error
	ErrKeyExists       error
	ErrInvalid         error
}

// RestoreSQLiteVaultResult summarizes what [RestoreVaultFromSQLiteDump] restored.
type RestoreSQLiteVaultResult struct {
	Accounts               int
	Items                  int
	UnmatchedUsers         []string
	BackupPasswordAccounts []string
	RestoredAccounts       []string
	RestoredUserIDs        []int64
}

// RestoreVaultFromSQLiteDump restores vault_keys and vault_items from a
// canonical SQLite dump into liveDB in a single atomic transaction, matching
// accounts by exact username without any duplicate DDL schemas or ATTACH.
func RestoreVaultFromSQLiteDump(ctx context.Context, liveDB *sql.DB, params RestoreSQLiteVaultParams) (RestoreSQLiteVaultResult, error) {
	if err := RequireSQLite(liveDB, "SQLite vault restore", 4607); err != nil {
		return RestoreSQLiteVaultResult{}, err
	}
	dumpDB, err := openReadOnlySQLiteDump(params.DumpPath)
	if err != nil {
		return RestoreSQLiteVaultResult{}, err
	}
	defer dumpDB.Close()

	conn, rollback, commit, err := beginSQLiteRestoreTx(ctx, liveDB)
	if err != nil {
		return RestoreSQLiteVaultResult{}, err
	}
	defer rollback()

	var occupied bool
	if err := conn.QueryRowContext(ctx, `SELECT EXISTS (SELECT 1 FROM vault_items)`).Scan(&occupied); err != nil {
		return RestoreSQLiteVaultResult{}, fmt.Errorf("check live vault tables: %w", err)
	}
	if occupied {
		return RestoreSQLiteVaultResult{}, params.ErrNotEmpty
	}

	users, err := mapDumpUsers(ctx, dumpDB, conn)
	if err != nil {
		return RestoreSQLiteVaultResult{}, err
	}

	// Refuse if any backed-up vault key belongs to a username missing on this Quark.
	dumpKeyUserIDs, err := queryInt64Set(ctx, dumpDB, `SELECT user_id FROM vault_keys`)
	if err != nil {
		return RestoreSQLiteVaultResult{}, fmt.Errorf("read backup vault keys: %w", err)
	}
	var missing []string
	for backupUID := range dumpKeyUserIDs {
		if _, ok := users.backupToLive[backupUID]; !ok {
			if name := users.backupName[backupUID]; name != "" {
				missing = append(missing, name)
			}
		}
	}
	if len(missing) > 0 {
		slices.Sort(missing)
		return RestoreSQLiteVaultResult{}, fmt.Errorf("%w (%s)", params.ErrAccountMissing, strings.Join(missing, ", "))
	}

	// Refuse if any matched account already holds a vault key on this Quark.
	liveKeyUserIDs, err := queryInt64Set(ctx, conn, `SELECT user_id FROM vault_keys`)
	if err != nil {
		return RestoreSQLiteVaultResult{}, fmt.Errorf("read live vault keys: %w", err)
	}
	var existing []string
	for backupUID := range dumpKeyUserIDs {
		if liveUID, ok := users.backupToLive[backupUID]; ok && liveKeyUserIDs[liveUID] {
			existing = append(existing, users.liveName[liveUID])
		}
	}
	if len(existing) > 0 {
		slices.Sort(existing)
		return RestoreSQLiteVaultResult{}, fmt.Errorf("%w (%s)", params.ErrKeyExists, strings.Join(existing, ", "))
	}

	// Validate every key and item in the dump against API write bounds.
	if err := validateDumpVaultRows(ctx, dumpDB, params); err != nil {
		return RestoreSQLiteVaultResult{}, err
	}

	// Collect salt_pw per matched live account before copying so we can detect
	// vaults wrapped under an older salt.
	backupSalts := map[int64][]byte{}
	dumpItemUserIDs := map[int64]bool{}
	keysCopied, err := copyDumpTable(ctx, dumpDB, conn, "vault_keys", "", func(idx map[string]int, vals []any) bool {
		liveUID, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive)
		if !ok {
			return false
		}
		if sIdx, has := idx["salt_pw"]; has {
			if b, ok := vals[sIdx].([]byte); ok {
				backupSalts[liveUID] = slices.Clone(b)
			}
		}
		return true
	})
	if err != nil {
		return RestoreSQLiteVaultResult{}, err
	}
	itemsCopied, err := copyDumpTable(ctx, dumpDB, conn, "vault_items", "", func(idx map[string]int, vals []any) bool {
		liveUID, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive)
		if !ok {
			return false
		}
		dumpItemUserIDs[liveUID] = true
		return true
	})
	if err != nil {
		return RestoreSQLiteVaultResult{}, err
	}

	restoredSet := map[string]int64{}
	for backupUID := range dumpKeyUserIDs {
		if liveUID, ok := users.backupToLive[backupUID]; ok {
			restoredSet[users.liveName[liveUID]] = liveUID
		}
	}
	for liveUID := range dumpItemUserIDs {
		restoredSet[users.liveName[liveUID]] = liveUID
	}
	restoredNames := slices.Sorted(maps.Keys(restoredSet))
	restoredIDs := make([]int64, 0, len(restoredNames))
	var backupPasswordAccounts []string
	for _, name := range restoredNames {
		liveUID := restoredSet[name]
		restoredIDs = append(restoredIDs, liveUID)
		if salt, ok := backupSalts[liveUID]; ok {
			if base64.StdEncoding.EncodeToString(salt) != users.liveAuthSalt[liveUID] {
				backupPasswordAccounts = append(backupPasswordAccounts, name)
			}
		}
	}

	if err := commit(); err != nil {
		return RestoreSQLiteVaultResult{}, fmt.Errorf("commit vault restore: %w", err)
	}
	return RestoreSQLiteVaultResult{
		Accounts:               int(keysCopied),
		Items:                  int(itemsCopied),
		UnmatchedUsers:         users.unmatched,
		BackupPasswordAccounts: backupPasswordAccounts,
		RestoredAccounts:       restoredNames,
		RestoredUserIDs:        restoredIDs,
	}, nil
}

func validateDumpVaultRows(ctx context.Context, dumpDB *sql.DB, params RestoreSQLiteVaultParams) error {
	invalid := map[string]bool{}
	if params.ValidateKey != nil {
		rows, err := dumpDB.QueryContext(ctx, `
			SELECT u.username, k.wrapped_by_password, k.salt_pw, k.wrapped_by_phrase, k.salt_rp, k.kdf_params
			FROM vault_keys AS k
			JOIN users AS u ON u.id = k.user_id`)
		if err != nil {
			return fmt.Errorf("read backup vault keys: %w", err)
		}
		for rows.Next() {
			var r SQLiteVaultKeyRow
			if err := rows.Scan(&r.Username, &r.WrappedByPassword, &r.SaltPw, &r.WrappedByPhrase, &r.SaltRp, &r.KdfParams); err != nil {
				rows.Close()
				return fmt.Errorf("scan backup vault key: %w", err)
			}
			if params.ValidateKey(r) != nil {
				invalid[r.Username] = true
			}
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return fmt.Errorf("read backup vault keys: %w", err)
		}
	}

	if params.MaxCiphertextBytes > 0 {
		oversized, err := queryStringList(ctx, dumpDB, `
			SELECT DISTINCT u.username FROM vault_items AS i
			JOIN users AS u ON u.id = i.user_id
			WHERE length(i.ciphertext) > ?`, params.MaxCiphertextBytes)
		if err != nil {
			return fmt.Errorf("check backup vault item sizes: %w", err)
		}
		for _, username := range oversized {
			invalid[username] = true
		}
	}

	if params.ValidateItem != nil {
		q := `SELECT u.username, i.ciphertext, i.nonce, i.format_version FROM vault_items AS i JOIN users AS u ON u.id = i.user_id`
		var args []any
		if params.MaxCiphertextBytes > 0 {
			q += ` WHERE length(i.ciphertext) <= ?`
			args = append(args, params.MaxCiphertextBytes)
		}
		rows, err := dumpDB.QueryContext(ctx, q, args...)
		if err != nil {
			return fmt.Errorf("read backup vault items: %w", err)
		}
		for rows.Next() {
			var r SQLiteVaultItemRow
			if err := rows.Scan(&r.Username, &r.Ciphertext, &r.Nonce, &r.FormatVersion); err != nil {
				rows.Close()
				return fmt.Errorf("scan backup vault item: %w", err)
			}
			if params.ValidateItem(r) != nil {
				invalid[r.Username] = true
			}
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return fmt.Errorf("read backup vault items: %w", err)
		}
	}

	if len(invalid) > 0 {
		names := slices.Sorted(maps.Keys(invalid))
		return fmt.Errorf("%w (%s)", params.ErrInvalid, strings.Join(names, ", "))
	}
	return nil
}

// RestoreSQLiteChatParams configures [RestoreChatFromSQLiteDump].
type RestoreSQLiteChatParams struct {
	DumpPath    string
	ErrNotEmpty error
}

// RestoreSQLiteChatResult summarizes what [RestoreChatFromSQLiteDump] restored.
type RestoreSQLiteChatResult struct {
	Channels       int
	Messages       int
	UnmatchedUsers []string
}

// RestoreChatFromSQLiteDump restores all chat tables from a canonical SQLite
// dump into liveDB in a single atomic transaction, matching accounts by
// username and groups by name without duplicate DDL schemas or ATTACH.
func RestoreChatFromSQLiteDump(ctx context.Context, liveDB *sql.DB, params RestoreSQLiteChatParams) (RestoreSQLiteChatResult, error) {
	if err := RequireSQLite(liveDB, "SQLite chat restore", 4607); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	dumpDB, err := openReadOnlySQLiteDump(params.DumpPath)
	if err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	defer dumpDB.Close()

	conn, rollback, commit, err := beginSQLiteRestoreTx(ctx, liveDB)
	if err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	defer rollback()

	var occupied bool
	if err := conn.QueryRowContext(ctx, `
		SELECT EXISTS (SELECT 1 FROM chat_messages)
		    OR EXISTS (SELECT 1 FROM chat_channels WHERE is_default = 0)`).Scan(&occupied); err != nil {
		return RestoreSQLiteChatResult{}, fmt.Errorf("check live chat tables: %w", err)
	}
	if occupied {
		return RestoreSQLiteChatResult{}, params.ErrNotEmpty
	}

	users, err := mapDumpUsers(ctx, dumpDB, conn)
	if err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	groupMap, err := mapDumpGroups(ctx, dumpDB, conn)
	if err != nil {
		return RestoreSQLiteChatResult{}, err
	}

	if _, err := conn.ExecContext(ctx, `DELETE FROM chat_servers`); err != nil {
		return RestoreSQLiteChatResult{}, fmt.Errorf("clear seeded chat: %w", err)
	}

	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_servers", "", nil); err != nil {
		return RestoreSQLiteChatResult{}, err
	}

	dmChannels := map[int64]bool{}
	channelsCopied, err := copyDumpTable(ctx, dumpDB, conn, "chat_channels", "", func(idx map[string]int, vals []any) bool {
		remapNullableID(vals, idx["created_by"], users.backupToLive)
		if dmIdx, ok := idx["dm_key"]; ok {
			vals[dmIdx] = nil
		}
		if kindIdx, ok := idx["kind"]; ok {
			if k, ok := vals[kindIdx].(string); ok && k == "dm" {
				if id, ok := asInt64(vals[idx["id"]]); ok {
					dmChannels[id] = true
				}
			}
		}
		return true
	})
	if err != nil {
		return RestoreSQLiteChatResult{}, err
	}

	backupMembersByChannel := map[int64]int{}
	restoredUsersByChannel := map[int64][]int64{}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_channel_members", "", func(idx map[string]int, vals []any) bool {
		chID, _ := asInt64(vals[idx["channel_id"]])
		backupMembersByChannel[chID]++
		uid := remapNullableID(vals, idx["user_id"], users.backupToLive)
		gid := remapNullableID(vals, idx["group_id"], groupMap)
		if uid == nil && gid == nil {
			return false
		}
		if uid != nil {
			restoredUsersByChannel[chID] = append(restoredUsersByChannel[chID], *uid)
		}
		return true
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}

	// Recompute dm_key only for DMs where every backup member matched a live account.
	for chID := range dmChannels {
		liveUsers := restoredUsersByChannel[chID]
		if len(liveUsers) == 0 || len(liveUsers) != backupMembersByChannel[chID] {
			continue
		}
		slices.Sort(liveUsers)
		parts := make([]string, len(liveUsers))
		for i, u := range liveUsers {
			parts[i] = strconv.FormatInt(u, 10)
		}
		if _, err := conn.ExecContext(ctx, `UPDATE chat_channels SET dm_key = ? WHERE id = ?`, strings.Join(parts, ","), chID); err != nil {
			return RestoreSQLiteChatResult{}, fmt.Errorf("recompute dm_key: %w", err)
		}
	}

	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_channel_pseudonyms", "", func(idx map[string]int, vals []any) bool {
		_, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive)
		return ok
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_channel_joins", "", func(idx map[string]int, vals []any) bool {
		_, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive)
		return ok
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "user_chat_keys", "OR REPLACE", func(idx map[string]int, vals []any) bool {
		_, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive)
		return ok
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_channel_keys", "", func(idx map[string]int, vals []any) bool {
		remapNullableID(vals, idx["created_by"], users.backupToLive)
		return true
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_key_grants", "", func(idx map[string]int, vals []any) bool {
		backupUID, hasBackupUID := asInt64(vals[idx["user_id"]])
		liveUID := remapNullableID(vals, idx["user_id"], users.backupToLive)
		if hasBackupUID && liveUID != nil && *liveUID != backupUID {
			// Grant signatures cover the recipient's account ID; skip if ID changed.
			return false
		}
		remapNullableID(vals, idx["granted_by"], users.backupToLive)
		return true
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_channel_events", "", func(idx map[string]int, vals []any) bool {
		remapNullableID(vals, idx["actor_id"], users.backupToLive)
		return true
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	messagesCopied, err := copyDumpTable(ctx, dumpDB, conn, "chat_messages", "", func(idx map[string]int, vals []any) bool {
		remapNullableID(vals, idx["author_id"], users.backupToLive)
		if cIdx, ok := idx["client_message_id"]; ok {
			vals[cIdx] = nil
		}
		return true
	})
	if err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_reactions", "", func(idx map[string]int, vals []any) bool {
		_, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive)
		return ok
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_polls", "", nil); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_poll_answers", "", func(idx map[string]int, vals []any) bool {
		uid := remapNullableID(vals, idx["user_id"], users.backupToLive)
		hasVoterTag := false
		if vtIdx, ok := idx["voter_tag"]; ok && vals[vtIdx] != nil {
			hasVoterTag = true
		}
		return uid != nil || hasVoterTag
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "chat_attachments", "", func(idx map[string]int, vals []any) bool {
		_, ok := remapRequiredID(vals, idx["uploader_id"], users.backupToLive)
		return ok
	}); err != nil {
		return RestoreSQLiteChatResult{}, err
	}

	if err := commit(); err != nil {
		return RestoreSQLiteChatResult{}, fmt.Errorf("commit chat restore: %w", err)
	}
	return RestoreSQLiteChatResult{
		Channels:       int(channelsCopied),
		Messages:       int(messagesCopied),
		UnmatchedUsers: users.unmatched,
	}, nil
}

// RestoreSQLiteLibraryParams configures [RestoreLibraryFromSQLiteDump].
type RestoreSQLiteLibraryParams struct {
	DumpPath        string
	MovedSerials    map[string]string
	AttachedSerials []string
	ErrNotEmpty     error
}

// RestoreSQLiteLibraryResult summarizes what [RestoreLibraryFromSQLiteDump] restored.
type RestoreSQLiteLibraryResult struct {
	Albums               int
	AlbumItems           int
	Favorites            int
	Settings             int
	UnattachedDriveItems int
	UnmatchedUsers       []string
}

// RestoreLibraryFromSQLiteDump restores albums, favorites, visibility marks,
// tags, user settings, and photo backup records from a canonical SQLite dump
// into liveDB in a single atomic transaction without duplicate DDL schemas.
func RestoreLibraryFromSQLiteDump(ctx context.Context, liveDB *sql.DB, params RestoreSQLiteLibraryParams) (RestoreSQLiteLibraryResult, error) {
	if err := RequireSQLite(liveDB, "SQLite library restore", 4607); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}
	dumpDB, err := openReadOnlySQLiteDump(params.DumpPath)
	if err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}
	defer dumpDB.Close()

	conn, rollback, commit, err := beginSQLiteRestoreTx(ctx, liveDB)
	if err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}
	defer rollback()

	var occupied bool
	if err := conn.QueryRowContext(ctx, `
		SELECT EXISTS (SELECT 1 FROM photo_albums WHERE smart_type IS NULL OR rules IS NOT NULL)
		    OR EXISTS (SELECT 1 FROM photo_favorites)
		    OR EXISTS (SELECT 1 FROM photo_visibility)
		    OR EXISTS (SELECT 1 FROM photo_tags)
		    OR EXISTS (SELECT 1 FROM photo_captions)`).Scan(&occupied); err != nil {
		return RestoreSQLiteLibraryResult{}, fmt.Errorf("check live library tables: %w", err)
	}
	if occupied {
		return RestoreSQLiteLibraryResult{}, params.ErrNotEmpty
	}

	users, err := mapDumpUsers(ctx, dumpDB, conn)
	if err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	if _, err := conn.ExecContext(ctx, `DELETE FROM photo_albums`); err != nil {
		return RestoreSQLiteLibraryResult{}, fmt.Errorf("clear system albums: %w", err)
	}
	if _, err := conn.ExecContext(ctx, `DELETE FROM photo_backup_devices`); err != nil {
		return RestoreSQLiteLibraryResult{}, fmt.Errorf("clear backup devices: %w", err)
	}

	remapSerial := func(idx map[string]int, vals []any) {
		if sIdx, ok := idx["device_serial"]; ok {
			if s, ok := vals[sIdx].(string); ok {
				if moved, found := params.MovedSerials[s]; found {
					vals[sIdx] = moved
				}
			}
		}
	}

	restoredAlbums := map[int64]bool{}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "photo_albums", "", func(idx map[string]int, vals []any) bool {
		if _, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive); !ok {
			return false
		}
		if id, ok := asInt64(vals[idx["id"]]); ok {
			restoredAlbums[id] = true
		}
		return true
	}); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	albumItemsCopied, err := copyDumpTable(ctx, dumpDB, conn, "photo_album_items", "OR IGNORE", func(idx map[string]int, vals []any) bool {
		if albumID, ok := asInt64(vals[idx["album_id"]]); !ok || !restoredAlbums[albumID] {
			return false
		}
		remapSerial(idx, vals)
		return true
	})
	if err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	if _, err := copyDumpTable(ctx, dumpDB, conn, "photo_album_exclusions", "OR IGNORE", func(idx map[string]int, vals []any) bool {
		if albumID, ok := asInt64(vals[idx["album_id"]]); !ok || !restoredAlbums[albumID] {
			return false
		}
		remapSerial(idx, vals)
		return true
	}); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	favoritesCopied, err := copyDumpTable(ctx, dumpDB, conn, "photo_favorites", "OR IGNORE", func(idx map[string]int, vals []any) bool {
		if _, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive); !ok {
			return false
		}
		remapSerial(idx, vals)
		return true
	})
	if err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	if _, err := copyDumpTable(ctx, dumpDB, conn, "photo_visibility", "OR IGNORE", func(idx map[string]int, vals []any) bool {
		if _, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive); !ok {
			return false
		}
		remapSerial(idx, vals)
		return true
	}); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	restoredTags := map[int64]bool{}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "photo_tags", "", func(idx map[string]int, vals []any) bool {
		if _, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive); !ok {
			return false
		}
		if id, ok := asInt64(vals[idx["id"]]); ok {
			restoredTags[id] = true
		}
		return true
	}); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	if _, err := copyDumpTable(ctx, dumpDB, conn, "photo_tag_items", "OR IGNORE", func(idx map[string]int, vals []any) bool {
		if tagID, ok := asInt64(vals[idx["tag_id"]]); !ok || !restoredTags[tagID] {
			return false
		}
		remapSerial(idx, vals)
		return true
	}); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	if _, err := copyDumpTable(ctx, dumpDB, conn, "photo_captions", "OR IGNORE", func(idx map[string]int, vals []any) bool {
		remapSerial(idx, vals)
		return true
	}); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	settingsCopied, err := copyDumpTable(ctx, dumpDB, conn, "user_settings", "OR REPLACE", func(idx map[string]int, vals []any) bool {
		_, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive)
		return ok
	})
	if err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	restoredDevices := map[int64]bool{}
	if _, err := copyDumpTable(ctx, dumpDB, conn, "photo_backup_devices", "", func(idx map[string]int, vals []any) bool {
		if _, ok := remapRequiredID(vals, idx["user_id"], users.backupToLive); !ok {
			return false
		}
		if id, ok := asInt64(vals[idx["id"]]); ok {
			restoredDevices[id] = true
		}
		return true
	}); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	if _, err := copyDumpTable(ctx, dumpDB, conn, "photo_backup_uploads", "", func(idx map[string]int, vals []any) bool {
		if devID, ok := asInt64(vals[idx["backup_device_id"]]); !ok || !restoredDevices[devID] {
			return false
		}
		remapSerial(idx, vals)
		return true
	}); err != nil {
		return RestoreSQLiteLibraryResult{}, err
	}

	var albums int
	if err := conn.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM photo_albums WHERE smart_type IS NULL OR rules IS NOT NULL`).Scan(&albums); err != nil {
		return RestoreSQLiteLibraryResult{}, fmt.Errorf("count restored albums: %w", err)
	}

	var unattached int
	if params.AttachedSerials != nil {
		attachedSet := make(map[string]bool, len(params.AttachedSerials))
		for _, s := range params.AttachedSerials {
			attachedSet[s] = true
		}
		for _, table := range []string{"photo_favorites", "photo_album_items", "photo_visibility", "photo_tag_items"} {
			rows, err := conn.QueryContext(ctx, `SELECT device_serial FROM `+pgx.Identifier{table}.Sanitize())
			if err != nil {
				return RestoreSQLiteLibraryResult{}, fmt.Errorf("count unattached items in %s: %w", table, err)
			}
			for rows.Next() {
				var serial string
				if err := rows.Scan(&serial); err != nil {
					rows.Close()
					return RestoreSQLiteLibraryResult{}, err
				}
				if !attachedSet[serial] {
					unattached++
				}
			}
			rows.Close()
			if err := rows.Err(); err != nil {
				return RestoreSQLiteLibraryResult{}, err
			}
		}
	}

	if err := commit(); err != nil {
		return RestoreSQLiteLibraryResult{}, fmt.Errorf("commit library restore: %w", err)
	}
	return RestoreSQLiteLibraryResult{
		Albums:               albums,
		AlbumItems:           int(albumItemsCopied),
		Favorites:            int(favoritesCopied),
		Settings:             int(settingsCopied),
		UnattachedDriveItems: unattached,
		UnmatchedUsers:       users.unmatched,
	}, nil
}

// --- Shared SQLite dump-to-live restore helpers ---

func beginSQLiteRestoreTx(ctx context.Context, liveDB *sql.DB) (conn *sql.Conn, rollback func(), commit func() error, err error) {
	conn, err = liveDB.Conn(ctx)
	if err != nil {
		return nil, nil, nil, err
	}
	if _, err := conn.ExecContext(ctx, `BEGIN IMMEDIATE`); err != nil {
		conn.Close()
		return nil, nil, nil, fmt.Errorf("begin SQLite restore: %w", err)
	}
	if _, err := conn.ExecContext(ctx, `PRAGMA defer_foreign_keys = ON`); err != nil {
		_, _ = conn.ExecContext(context.WithoutCancel(ctx), `ROLLBACK`)
		conn.Close()
		return nil, nil, nil, err
	}
	done := false
	rollback = func() {
		if !done {
			_, _ = conn.ExecContext(context.WithoutCancel(ctx), `ROLLBACK`)
			done = true
		}
		conn.Close()
	}
	commit = func() error {
		if _, err := conn.ExecContext(ctx, `COMMIT`); err != nil {
			return err
		}
		done = true
		return nil
	}
	return conn, rollback, commit, nil
}

type dumpUserMap struct {
	backupToLive map[int64]int64
	backupName   map[int64]string
	liveName     map[int64]string
	liveAuthSalt map[int64]string
	unmatched    []string
}

func mapDumpUsers(ctx context.Context, dumpDB *sql.DB, conn *sql.Conn) (dumpUserMap, error) {
	m := dumpUserMap{
		backupToLive: map[int64]int64{},
		backupName:   map[int64]string{},
		liveName:     map[int64]string{},
		liveAuthSalt: map[int64]string{},
	}
	liveByName := map[string]int64{}
	liveRows, err := conn.QueryContext(ctx, `SELECT id, username, auth_salt FROM users`)
	if err != nil {
		return m, fmt.Errorf("read live users: %w", err)
	}
	for liveRows.Next() {
		var id int64
		var username, authSalt string
		if err := liveRows.Scan(&id, &username, &authSalt); err != nil {
			liveRows.Close()
			return m, fmt.Errorf("scan live user: %w", err)
		}
		liveByName[username] = id
		m.liveName[id] = username
		m.liveAuthSalt[id] = authSalt
	}
	liveRows.Close()
	if err := liveRows.Err(); err != nil {
		return m, fmt.Errorf("read live users: %w", err)
	}

	dumpRows, err := dumpDB.QueryContext(ctx, `SELECT id, username FROM users`)
	if err != nil {
		return m, fmt.Errorf("read backup users: %w", err)
	}
	for dumpRows.Next() {
		var id int64
		var username string
		if err := dumpRows.Scan(&id, &username); err != nil {
			dumpRows.Close()
			return m, fmt.Errorf("scan backup user: %w", err)
		}
		m.backupName[id] = username
		if liveID, ok := liveByName[username]; ok {
			m.backupToLive[id] = liveID
		} else {
			m.unmatched = append(m.unmatched, username)
		}
	}
	dumpRows.Close()
	if err := dumpRows.Err(); err != nil {
		return m, fmt.Errorf("read backup users: %w", err)
	}
	slices.Sort(m.unmatched)
	return m, nil
}

func mapDumpGroups(ctx context.Context, dumpDB *sql.DB, conn *sql.Conn) (map[int64]int64, error) {
	liveByName := map[string]int64{}
	liveRows, err := conn.QueryContext(ctx, `SELECT id, name FROM groups`)
	if err != nil {
		return nil, fmt.Errorf("read live groups: %w", err)
	}
	for liveRows.Next() {
		var id int64
		var name string
		if err := liveRows.Scan(&id, &name); err != nil {
			liveRows.Close()
			return nil, fmt.Errorf("scan live group: %w", err)
		}
		liveByName[name] = id
	}
	liveRows.Close()
	if err := liveRows.Err(); err != nil {
		return nil, fmt.Errorf("read live groups: %w", err)
	}

	out := map[int64]int64{}
	dumpRows, err := dumpDB.QueryContext(ctx, `SELECT id, name FROM groups`)
	if err != nil {
		return nil, fmt.Errorf("read backup groups: %w", err)
	}
	for dumpRows.Next() {
		var id int64
		var name string
		if err := dumpRows.Scan(&id, &name); err != nil {
			dumpRows.Close()
			return nil, fmt.Errorf("scan backup group: %w", err)
		}
		if liveID, ok := liveByName[name]; ok {
			out[id] = liveID
		}
	}
	dumpRows.Close()
	if err := dumpRows.Err(); err != nil {
		return nil, fmt.Errorf("read backup groups: %w", err)
	}
	return out, nil
}

// copyDumpTable dynamically copies table rows from dumpDB into conn using the
// intersection of non-hidden columns reported by pragma_table_xinfo.
func copyDumpTable(
	ctx context.Context,
	dumpDB *sql.DB,
	conn *sql.Conn,
	table string,
	conflictClause string,
	transform func(colIndex map[string]int, vals []any) bool,
) (int64, error) {
	liveCols, err := tableColumns(ctx, conn, table)
	if err != nil {
		return 0, err
	}
	dumpCols, err := tableColumns(ctx, dumpDB, table)
	if err != nil {
		return 0, err
	}
	if len(dumpCols) == 0 {
		// Table absent from an older dump; nothing to copy.
		return 0, nil
	}
	dumpColSet := make(map[string]bool, len(dumpCols))
	for _, c := range dumpCols {
		dumpColSet[c] = true
	}
	cols := make([]string, 0, len(liveCols))
	colIndex := make(map[string]int, len(liveCols))
	for _, c := range liveCols {
		if dumpColSet[c] {
			colIndex[c] = len(cols)
			cols = append(cols, c)
		}
	}
	if len(cols) == 0 {
		return 0, nil
	}

	quoted := make([]string, len(cols))
	for i, c := range cols {
		quoted[i] = pgx.Identifier{c}.Sanitize()
	}
	colList := strings.Join(quoted, ", ")
	tbl := pgx.Identifier{table}.Sanitize()

	insertPrefix := "INSERT "
	if conflictClause != "" {
		insertPrefix += conflictClause + " "
	}
	stmt, err := conn.PrepareContext(ctx, insertPrefix+`INTO `+tbl+` (`+colList+`) VALUES (?`+strings.Repeat(", ?", len(cols)-1)+`)`)
	if err != nil {
		return 0, fmt.Errorf("prepare restore %s: %w", table, err)
	}
	defer stmt.Close()

	rows, err := dumpDB.QueryContext(ctx, `SELECT `+colList+` FROM `+tbl)
	if err != nil {
		return 0, fmt.Errorf("read backup %s: %w", table, err)
	}
	defer rows.Close()

	vals := make([]any, len(cols))
	pointers := make([]any, len(cols))
	for i := range vals {
		pointers[i] = &vals[i]
	}

	var copied int64
	for rows.Next() {
		if err := rows.Scan(pointers...); err != nil {
			return 0, fmt.Errorf("scan backup %s: %w", table, err)
		}
		for i, v := range vals {
			if blob, ok := v.([]byte); ok && blob == nil {
				vals[i] = []byte{}
			}
		}
		if transform != nil && !transform(colIndex, vals) {
			continue
		}
		res, err := stmt.ExecContext(ctx, vals...)
		if err != nil {
			return 0, fmt.Errorf("insert restored %s: %w", table, err)
		}
		if n, err := res.RowsAffected(); err == nil {
			copied += n
		}
	}
	if err := rows.Err(); err != nil {
		return 0, fmt.Errorf("iterate backup %s: %w", table, err)
	}
	return copied, nil
}

type queryer interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}

func tableColumns(ctx context.Context, q queryer, table string) ([]string, error) {
	rows, err := q.QueryContext(ctx, `SELECT name FROM pragma_table_xinfo(?) WHERE hidden = 0 ORDER BY cid`, table)
	if err != nil {
		return nil, fmt.Errorf("read columns of %s: %w", table, err)
	}
	return scanStrings(rows)
}

func queryInt64Set(ctx context.Context, q queryer, query string, args ...any) (map[int64]bool, error) {
	rows, err := q.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[int64]bool{}
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out[id] = true
	}
	return out, rows.Err()
}

func queryStringList(ctx context.Context, q queryer, query string, args ...any) ([]string, error) {
	rows, err := q.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	return scanStrings(rows)
}

func asInt64(v any) (int64, bool) {
	switch n := v.(type) {
	case int64:
		return n, true
	case int:
		return int64(n), true
	default:
		return 0, false
	}
}

func remapRequiredID(vals []any, col int, mapping map[int64]int64) (int64, bool) {
	id, ok := asInt64(vals[col])
	if !ok {
		return 0, false
	}
	liveID, ok := mapping[id]
	if !ok {
		return 0, false
	}
	vals[col] = liveID
	return liveID, true
}

func remapNullableID(vals []any, col int, mapping map[int64]int64) *int64 {
	if vals[col] == nil {
		return nil
	}
	id, ok := asInt64(vals[col])
	if !ok {
		vals[col] = nil
		return nil
	}
	liveID, ok := mapping[id]
	if !ok {
		vals[col] = nil
		return nil
	}
	vals[col] = liveID
	return &liveID
}
