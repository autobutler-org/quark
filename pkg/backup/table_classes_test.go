package backup

import (
	"database/sql"
	"slices"
	"strings"
	"testing"

	"github.com/autobutler-org/quark/internal/db/dbtest"
)

// The classes a table's rows fall in, as a snapshot sees them.
const (
	classChat    = "chat"    // in chat_backup.db
	classVault   = "vault"   // in vault_items_backup.db
	classLibrary = "library" // in library_backup.db
	// classDerived is rebuilt from the files, so a restore of the files
	// brings it back.
	classDerived = "derived"
)

// tableClasses says, for every table the migrations make, how a snapshot
// backs it up: the backup file it is in, derived, or the reason it is in
// none (#4214). A migration that adds a table adds it here, in its own
// change, or [TestEveryTableIsClassified] fails. A table holding per-account
// photo data is classLibrary, and joins libraryBackupTables with it.
//
// An FTS5 index and its shadow tables are not listed: [tableClass] gives them
// the class of the table they index.
var tableClasses = map[string]string{
	"chat_servers":            classChat,
	"chat_channels":           classChat,
	"chat_channel_members":    classChat,
	"chat_channel_pseudonyms": classChat,
	"user_chat_keys":          classChat,
	"chat_channel_keys":       classChat,
	"chat_key_grants":         classChat,
	"chat_channel_events":     classChat,
	"chat_channel_joins":      classChat,
	"chat_messages":           classChat,
	"chat_reactions":          classChat,
	"chat_polls":              classChat,
	"chat_poll_answers":       classChat,
	"chat_attachments":        classChat,

	"vault_keys":  classVault,
	"vault_items": classVault,

	"photo_albums":           classLibrary,
	"photo_album_items":      classLibrary,
	"photo_album_exclusions": classLibrary,
	"photo_favorites":        classLibrary,
	"user_settings":          classLibrary,
	"photo_backup_devices":   classLibrary,
	"photo_backup_uploads":   classLibrary,
	"photo_visibility":       classLibrary,
	"photo_tags":             classLibrary,
	"photo_tag_items":        classLibrary,
	"photo_captions":         classLibrary,

	"photo_hashes": classDerived,
	"file_index":   classDerived,
	"file_content": classDerived,
	"music_tracks": classDerived,

	"chat_read_markers":        "only how far each account has read; a restored chat starts unread",
	"chat_branch_read_markers": "only how far each account has read; a restored chat starts unread",
	"users":                    "accounts travel with quark bundle export, never onto a backup drive",
	"groups":                   "groups travel with quark bundle export",
	"group_members":            "groups travel with quark bundle export",
	"path_access":              "sharing grants travel with quark bundle export",
	"sessions":                 "sign-ins; everyone signs in again",
	"account_request_history":  "a log of decisions already made",
	"settings":                 "the Quark's own settings, and the secret that binds a backup to it",
	"install":                  "the identity of this install",
	"jobs":                     "job history of this install",
	"maintenance_runs":         "when this install last ran each task",
	"connected_devices":        "the apps signed in to this install",
	"device_names":             "what this Quark calls its drives; the manifest records each name",
	"device_roles":             "which drive does what on this Quark's hardware",
	"schema_migrations":        "golang-migrate's bookkeeping",
	"sqlite_sequence":          "SQLite's bookkeeping",
	"photo_rotations":          "one per photo, not per account; not in a snapshot yet (#2627)",
	"photo_edits":              "one per photo, not per account, like photo_rotations; not in a snapshot yet (#2627)",
	"calendars":                "not in a snapshot yet (#2627)",
	"calendar_events":          "not in a snapshot yet (#2627)",
	"feeds":                    "not in a snapshot yet (#2627)",
	"feed_entries":             "fetched again from each feed",
	"playback_state":           "not in a snapshot yet (#2627)",
}

// tableClass is the class tableClasses gives table, or of the table an FTS5
// index or shadow table (file_index_fts, file_index_fts_data) indexes.
func tableClass(table string) (string, bool) {
	if base, _, fts := strings.Cut(table, "_fts"); fts {
		table = base
	}
	class, ok := tableClasses[table]
	return class, ok
}

// unclassifiedTables is every table of d that tableClasses does not place.
func unclassifiedTables(t *testing.T, d *sql.DB) []string {
	t.Helper()
	rows, err := d.Query(`SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var missing []string
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			t.Fatal(err)
		}
		if _, ok := tableClass(name); !ok {
			missing = append(missing, name)
		}
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	return missing
}

// Whichever feature adds a table says how its data is backed up, or this
// fails (#4214).
func TestEveryTableIsClassified(t *testing.T) {
	live := dbtest.NewDB(t).Db
	if missing := unclassifiedTables(t, live); len(missing) != 0 {
		t.Errorf("%v: add each to tableClasses, as the backup file it is in, derived, or the reason it is in none;"+
			" per-account photo data joins libraryBackupTables", missing)
	}

	// The list and the backups agree on what each file holds.
	for class, tables := range map[string][]string{
		classChat: chatBackupTables, classVault: vaultBackup.tables, classLibrary: libraryBackupTables,
	} {
		var listed []string
		for table, c := range tableClasses {
			if c == class {
				listed = append(listed, table)
			}
		}
		slices.Sort(listed)
		if want := slices.Sorted(slices.Values(tables)); !slices.Equal(listed, want) {
			t.Errorf("tableClasses lists %v as %s, and the backup copies %v", listed, class, want)
		}
	}

	// A planted table nobody classified is caught.
	chatExec(t, live, `CREATE TABLE photo_doodles (user_id INTEGER, rel_path TEXT, doodle TEXT)`)
	if missing := unclassifiedTables(t, live); !slices.Equal(missing, []string{"photo_doodles"}) {
		t.Errorf("unclassifiedTables with photo_doodles planted = %v, want it alone", missing)
	}
}
