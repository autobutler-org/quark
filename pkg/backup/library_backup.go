package backup

import (
	"context"
	"database/sql"
	"errors"
	"fmt"

	"github.com/autobutler-org/quark/internal/db"
	"github.com/autobutler-org/quark/pkg/vfs"
)

const backupLibraryFilename = "library_backup.db"

// The reasons [ImportLibrary] turns a restore down that the caller can explain
// to whoever asked for it. Anything else it returns is a fault.
var (
	// ErrLibraryNotEmpty reports a live Quark where some account already has
	// an album of its own, a favorite, an archived or private photo, a tag, or
	// a photo carries a caption. A restore replaces the library; it never
	// merges. The empty system Favorites album each account starts with does
	// not count.
	ErrLibraryNotEmpty = errors.New("an account already has albums or favorites")
	// ErrLibraryBackupVersion reports a backup file in a format this build
	// does not read.
	ErrLibraryBackupVersion = errors.New("albums and favorites backup was written by a different version of Quark")
	// ErrLibraryRestoreRoleRequired reports a drive that does not have the
	// snapshot-backup role. Albums and favorites are only restored from the
	// drive the snapshots write to.
	ErrLibraryRestoreRoleRequired = errors.New("albums and favorites are restored only from a drive with the snapshot-backup role")
)

// libraryBackupTables is every table of per-account photo data and settings,
// parents before children. A table added to it also gets its DDL in
// db.LibraryBackupSchemaDDL, a version bump and a step in
// [libraryRestoreSteps].
var libraryBackupTables = []string{
	"photo_albums",
	"photo_album_items",
	"photo_album_exclusions",
	"photo_favorites",
	"photo_visibility",
	"photo_tags",
	"photo_tag_items",
	"photo_captions",
	"user_settings",
	"photo_backup_devices",
	"photo_backup_uploads",
}

// libraryBackup is the library's table backup, library_backup.db: each
// account's albums, favorites, archive and private marks (#3499), tags
// (#3567), the captions typed onto photos (#4176), settings,
// and which of its devices have copied photos (#4214).
var libraryBackup = tableBackup{
	filename:   backupLibraryFilename,
	feature:    "Albums and favorites backup",
	ddl:        db.LibraryBackupSchemaDDL,
	version:    db.LibraryBackupVersion,
	errVersion: ErrLibraryBackupVersion,
	errRole:    ErrLibraryRestoreRoleRequired,
	directory: []string{
		`INSERT INTO library_backup.users (id, username) SELECT id, username FROM main.users`,
	},
	tables: libraryBackupTables,
	occupied: `
		SELECT EXISTS (SELECT 1 FROM main.photo_albums WHERE smart_type IS NULL OR rules IS NOT NULL)
		    OR EXISTS (SELECT 1 FROM main.photo_favorites)
		    OR EXISTS (SELECT 1 FROM main.photo_visibility)
		    OR EXISTS (SELECT 1 FROM main.photo_tags)
		    OR EXISTS (SELECT 1 FROM main.photo_captions)`,
	errOccupied: ErrLibraryNotEmpty,
	steps:       libraryRestoreSteps,
	pgClear:     `DELETE FROM photo_albums`,
}

// libraryRestoreSteps is the library's restore, albums before their items.
// Raw SQL for the reason [chatRestoreSteps] gives. u is the backup account's
// row in temp.restore_users; the inner JOIN skips an account that is not on
// this Quark, as every one of these tables' ON DELETE CASCADE would have.
//
// s is a row of temp.restore_serials, which [libraryDrives.load] fills: a
// photo on a drive that is now attached under another serial follows it
// there, and any other keeps the serial the backup has.
var libraryRestoreSteps = []restoreStep{
	// What is live is only the empty system Favorites album of each account,
	// or occupied would have refused. Clearing them lets every album keep the
	// id its items and its sub-albums name. An account the backup does not
	// know gets its Favorites album back the next time it lists its albums
	// (favoritesutil.EnsureFavoritesAlbum).
	{"clear system albums", `DELETE FROM main.photo_albums`},
	// One statement, so a sub-album and its parent arrive together: SQLite
	// checks parent_id when the statement ends.
	{"photo_albums", `
		INSERT INTO main.photo_albums (id, name, parent_id, created_at, updated_at, smart_type, user_id, rules,
		    auto_add, auto_add_paused, cover_item_id)
		SELECT a.id, a.name, a.parent_id, a.created_at, a.updated_at, a.smart_type, u.live_id, a.rules,
		    a.auto_add, a.auto_add_paused, a.cover_item_id
		FROM library_backup.photo_albums AS a
		JOIN temp.restore_users AS u ON u.backup_id = a.user_id`},
	// OR IGNORE: a drive that changed serial can bring a photo to a path the
	// album already holds. Items keep their ids, so an album's cover_item_id
	// still names its cover; one left out reads as no cover chosen (#4194).
	{"photo_album_items", `
		INSERT OR IGNORE INTO main.photo_album_items (id, album_id, device_serial, rel_path, added_at, auto_added,
		    sort_position)
		SELECT i.id, i.album_id, COALESCE(s.live_serial, i.device_serial), i.rel_path, i.added_at, i.auto_added,
		    i.sort_position
		FROM library_backup.photo_album_items AS i
		JOIN main.photo_albums AS a ON a.id = i.album_id
		LEFT JOIN temp.restore_serials AS s ON s.backup_serial = i.device_serial`},
	// A photo taken out of a collection, or of an album that fills itself,
	// stays out of it (#3570, #3568).
	{"photo_album_exclusions", `
		INSERT OR IGNORE INTO main.photo_album_exclusions (id, album_id, device_serial, rel_path, created_at)
		SELECT e.id, e.album_id, COALESCE(s.live_serial, e.device_serial), e.rel_path, e.created_at
		FROM library_backup.photo_album_exclusions AS e
		JOIN main.photo_albums AS a ON a.id = e.album_id
		LEFT JOIN temp.restore_serials AS s ON s.backup_serial = e.device_serial`},
	{"photo_favorites", `
		INSERT OR IGNORE INTO main.photo_favorites (id, user_id, device_serial, rel_path, created_at)
		SELECT f.id, u.live_id, COALESCE(s.live_serial, f.device_serial), f.rel_path, f.created_at
		FROM library_backup.photo_favorites AS f
		JOIN temp.restore_users AS u ON u.backup_id = f.user_id
		LEFT JOIN temp.restore_serials AS s ON s.backup_serial = f.device_serial`},
	// A private photo has to come back private, or a restore would put it
	// back in its owner's library (#3499).
	{"photo_visibility", `
		INSERT OR IGNORE INTO main.photo_visibility (id, user_id, device_serial, rel_path, state, created_at)
		SELECT v.id, u.live_id, COALESCE(s.live_serial, v.device_serial), v.rel_path, v.state, v.created_at
		FROM library_backup.photo_visibility AS v
		JOIN temp.restore_users AS u ON u.backup_id = v.user_id
		LEFT JOIN temp.restore_serials AS s ON s.backup_serial = v.device_serial`},
	// Tags keep their ids, which their items name; occupied has made sure no
	// account here has one yet. An item follows its photo's drive like a
	// favorite does, and goes with a tag whose account is not here.
	{"photo_tags", `
		INSERT INTO main.photo_tags (id, user_id, name, name_key, created_at)
		SELECT t.id, u.live_id, t.name, t.name_key, t.created_at
		FROM library_backup.photo_tags AS t
		JOIN temp.restore_users AS u ON u.backup_id = t.user_id`},
	{"photo_tag_items", `
		INSERT OR IGNORE INTO main.photo_tag_items (id, tag_id, device_serial, rel_path, added_at)
		SELECT i.id, i.tag_id, COALESCE(s.live_serial, i.device_serial), i.rel_path, i.added_at
		FROM library_backup.photo_tag_items AS i
		JOIN main.photo_tags AS t ON t.id = i.tag_id
		LEFT JOIN temp.restore_serials AS s ON s.backup_serial = i.device_serial`},
	// A caption belongs to the photo, not an account, so every one comes
	// back, following its photo's drive; occupied has made sure none is here.
	{"photo_captions", `
		INSERT OR IGNORE INTO main.photo_captions (id, device_serial, rel_path, caption, updated_at)
		SELECT c.id, COALESCE(s.live_serial, c.device_serial), c.rel_path, c.caption, c.updated_at
		FROM library_backup.photo_captions AS c
		LEFT JOIN temp.restore_serials AS s ON s.backup_serial = c.device_serial`},
	// OR REPLACE: an account on the new install may have chosen a theme
	// already, and the backup's settings are the ones being restored. An
	// account the backup does not know keeps what it chose.
	{"user_settings", `
		INSERT OR REPLACE INTO main.user_settings (user_id, settings)
		SELECT u.live_id, s.settings
		FROM library_backup.user_settings AS s
		JOIN temp.restore_users AS u ON u.backup_id = s.user_id`},
	// Devices before the photos they copied. An account the backup does not
	// know drops its devices, and the uploads go with them.
	{"clear backup devices", `DELETE FROM main.photo_backup_devices`},
	{"photo_backup_devices", `
		INSERT INTO main.photo_backup_devices (id, user_id, client_id, platform, library_count, library_newest_at, library_checked_at, last_upload_at, created_at)
		SELECT d.id, u.live_id, d.client_id, d.platform, d.library_count, d.library_newest_at, d.library_checked_at, d.last_upload_at, d.created_at
		FROM library_backup.photo_backup_devices AS d
		JOIN temp.restore_users AS u ON u.backup_id = d.user_id`},
	{"photo_backup_uploads", `
		INSERT INTO main.photo_backup_uploads (id, backup_device_id, device_serial, rel_path)
		SELECT u.id, u.backup_device_id, COALESCE(s.live_serial, u.device_serial), u.rel_path
		FROM library_backup.photo_backup_uploads AS u
		JOIN main.photo_backup_devices AS d ON d.id = u.backup_device_id
		LEFT JOIN temp.restore_serials AS s ON s.backup_serial = u.device_serial`},
}

// libraryDrives is what a restore knows about the drives the backup's rows
// name. The zero value knows nothing: no row changes serial, and none is
// counted as naming a drive that is away.
type libraryDrives struct {
	// moved maps a serial in the backup to the serial its drive is attached
	// under now.
	moved map[string]string
	// attached is every attached drive's serial, "" for built-in storage. Nil
	// leaves [LibraryImportResult.UnattachedDriveItems] at 0.
	attached []string
}

// load makes temp.restore_serials and temp.restore_attached on the restore's
// connection, for [libraryRestoreSteps] and [libraryDrives.count]. A handful
// of rows each: one per drive.
func (d libraryDrives) load(ctx context.Context, conn *sql.Conn) error {
	if _, err := conn.ExecContext(ctx, `
		CREATE TEMP TABLE restore_serials (backup_serial TEXT PRIMARY KEY, live_serial TEXT NOT NULL)`); err != nil {
		return fmt.Errorf("restore %s (map drives): %w", backupLibraryFilename, err)
	}
	if _, err := conn.ExecContext(ctx, `CREATE TEMP TABLE restore_attached (serial TEXT PRIMARY KEY)`); err != nil {
		return fmt.Errorf("restore %s (list drives): %w", backupLibraryFilename, err)
	}
	for from, to := range d.moved {
		if _, err := conn.ExecContext(ctx, `INSERT INTO temp.restore_serials VALUES (?, ?)`, from, to); err != nil {
			return fmt.Errorf("restore %s (map drives): %w", backupLibraryFilename, err)
		}
	}
	for _, serial := range d.attached {
		if _, err := conn.ExecContext(ctx, `INSERT OR IGNORE INTO temp.restore_attached VALUES (?)`, serial); err != nil {
			return fmt.Errorf("restore %s (list drives): %w", backupLibraryFilename, err)
		}
	}
	return nil
}

// count reads, once the steps have run, the albums accounts made themselves
// and the favorites, album items, marks and tags left naming a drive that is
// not attached.
func (d libraryDrives) count(ctx context.Context, conn *sql.Conn) (albums, unattached int, err error) {
	if err := conn.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM main.photo_albums WHERE smart_type IS NULL OR rules IS NOT NULL`).Scan(&albums); err != nil {
		return 0, 0, fmt.Errorf("restore %s (count albums): %w", backupLibraryFilename, err)
	}
	if d.attached == nil {
		return albums, 0, nil
	}
	if err := conn.QueryRowContext(ctx, `
		SELECT (SELECT COUNT(*) FROM main.photo_favorites
		        WHERE device_serial NOT IN (SELECT serial FROM temp.restore_attached))
		     + (SELECT COUNT(*) FROM main.photo_album_items
		        WHERE device_serial NOT IN (SELECT serial FROM temp.restore_attached))
		     + (SELECT COUNT(*) FROM main.photo_visibility
		        WHERE device_serial NOT IN (SELECT serial FROM temp.restore_attached))
		     + (SELECT COUNT(*) FROM main.photo_tag_items
		        WHERE device_serial NOT IN (SELECT serial FROM temp.restore_attached))
		     + (SELECT COUNT(*) FROM main.photo_captions
		        WHERE device_serial NOT IN (SELECT serial FROM temp.restore_attached))`).Scan(&unattached); err != nil {
		return 0, 0, fmt.Errorf("restore %s (count drives): %w", backupLibraryFilename, err)
	}
	return albums, unattached, nil
}

// movedSerials maps the serial of each drive a run was taken from to the
// serial that drive is attached under now, for the drives where the two
// differ. attached is every attached drive's name by serial.
//
// A manifest records a drive's serial and its name, and the name is all that
// is left to know it by when the serial changed, as it does in another
// enclosure. So a drive counts as the same one only when the manifest's drive
// is not attached, exactly one attached drive the run does not know has its
// name, and no other drive of the run that is away shares it. Anything less
// certain maps nothing, and the rows keep the serial they have.
func movedSerials(drives []ManifestDrive, attached map[string]string) map[string]string {
	known := make(map[string]bool, len(drives))
	away := make(map[string]int)
	for _, d := range drives {
		known[d.Serial] = true
		if _, here := attached[d.Serial]; !here {
			away[d.Name]++
		}
	}
	moved := map[string]string{}
	for _, d := range drives {
		if _, here := attached[d.Serial]; here || d.Name == "" || away[d.Name] != 1 {
			continue
		}
		var candidates []string
		for serial, name := range attached {
			if serial != "" && name == d.Name && !known[serial] {
				candidates = append(candidates, serial)
			}
		}
		if len(candidates) == 1 {
			moved[d.Serial] = candidates[0]
		}
	}
	return moved
}

// ExportLibrary writes each account's albums, favorites, archive and private marks, tags and settings in
// liveDB to library_backup.db (SQLite) or library_backup.dump (PostgreSQL) in
// targetDir and returns its path (#4214, #4606). It asks for no password: the
// rows name albums and photos, which the files beside them on the drive
// already show.
//
// A failed export leaves the previous backup whole.
func ExportLibrary(ctx context.Context, liveDB *sql.DB, targetDir string) (string, error) {
	return libraryBackup.export(ctx, liveDB, targetDir, nil)
}

// ImportLibrary restores the library_backup.db that [ExportLibrary] wrote to
// backupDir into liveDB, in one transaction: a refused or failed restore
// changes nothing.
//
// It restores only onto a Quark where no account has an album of its own or a
// favorite, and answers [ErrLibraryNotEmpty] otherwise. The empty system
// Favorites albums are replaced by the backup's, and every album keeps its
// id. An account's settings are replaced by the ones the backup has for it.
//
// The backup does not carry accounts, so every account a row names is looked
// up by username on this Quark. The albums, favorites and settings of an
// account that is not here are left out, and its username comes back in the
// result. Every row keeps the drive serial the backup has; [RestoreLibrary]
// is what follows a drive to a new serial.
//
// On SQLite it attaches library_backup.db to the live connection; on
// PostgreSQL it restores library tables via pg_restore from library_backup.dump
// or the full snapshot dump postgres_backup.dump (#4606).
func ImportLibrary(ctx context.Context, liveDB *sql.DB, backupDir string) (LibraryImportResult, error) {
	return importLibrary(ctx, liveDB, backupDir, libraryDrives{})
}

// importLibrary is [ImportLibrary] with what the caller knows of the drives.
func importLibrary(ctx context.Context, liveDB *sql.DB, backupDir string, drives libraryDrives) (LibraryImportResult, error) {
	var albums, unattached int
	b := libraryBackup
	b.check = drives.load
	b.settle = func(ctx context.Context, conn *sql.Conn) (restoreReport, error) {
		var err error
		albums, unattached, err = drives.count(ctx, conn)
		return restoreReport{}, err
	}
	b.pgSettle = func(ctx context.Context, pgDB *sql.DB) (restoreReport, error) {
		if err := pgDB.QueryRowContext(ctx,
			`SELECT COUNT(*) FROM photo_albums WHERE smart_type IS NULL OR rules IS NOT NULL`,
		).Scan(&albums); err != nil {
			return restoreReport{}, fmt.Errorf("count restored albums: %w", err)
		}
		return restoreReport{}, nil
	}
	rows, unmatched, _, err := b.restore(ctx, liveDB, backupDir)
	if err != nil {
		return LibraryImportResult{}, err
	}
	return LibraryImportResult{
		Albums:               albums,
		AlbumItems:           int(rows["photo_album_items"]),
		Favorites:            int(rows["photo_favorites"]),
		Settings:             int(rows["user_settings"]),
		UnattachedDriveItems: unattached,
		UnmatchedUsers:       unmatched,
	}, nil
}

// RestoreLibrary restores, as [ImportLibrary] does, the library backup a
// snapshot wrote to the drive params.DeviceSerial names, from the run
// params.Run names or the newest complete one (#4214). The drive, the run and
// the file are checked as [RestoreVault] checks them, except that a drive
// without the snapshot-backup role is [ErrLibraryRestoreRoleRequired].
//
// A favorite or album item names its photo's drive by serial. When the run's
// manifest names a drive that is now attached under another serial
// ([movedSerials]), the rows are rewritten to that serial. Rows naming a
// drive that is not attached are kept as they are, and counted in
// [LibraryImportResult.UnattachedDriveItems].
func RestoreLibrary(params RestoreLibraryParams) (LibraryImportResult, error) {
	run, dir, err := libraryBackup.fromDrive(params.RestoreVaultParams)
	if err != nil {
		return LibraryImportResult{}, err
	}
	names := driveNames(params.Storage)
	attached := map[string]string{}
	drives := libraryDrives{attached: []string{}}
	for serial := range vfs.FilesNamespaces(params.Registry) {
		attached[serial] = names[serial]
		drives.attached = append(drives.attached, serial)
	}
	drives.moved = movedSerials(run.Drives, attached)

	result, err := importLibrary(params.Ctx, params.LiveDB, dir, drives)
	if err != nil {
		return LibraryImportResult{}, err
	}
	result.Run = run.Folder
	return result, nil
}
