package db

// LibraryBackupVersion is the format of the library backup file, stored in
// its user_version. It moves when LibraryBackupSchemaDDL does, and a restore
// refuses a version it does not know rather than guess at its columns.
const LibraryBackupVersion = 1

// LibraryBackupSchemaDDL is the schema of the library backup file pkg/backup
// writes beside a snapshot (#4214), library_backup.db: each account's albums,
// favorites and settings. Like ChatBackupSchemaDDL it is a transport format:
// each table has the live table's columns in the live table's order and none
// of its constraints, which the live schema enforces again when a restore
// loads the rows.
//
// Nothing in it is ciphertext. It names albums and the photos in them, which
// the files beside it on the drive already show. users is the directory a
// restore matches accounts through, and holds no hash.
//
// A migration that changes one of these tables changes this too, and bumps
// LibraryBackupVersion; TestLibraryBackupSchema_MatchesLiveTables in
// pkg/backup fails until the columns agree. A new table holding per-account
// photo data joins this file in the migration's own change: the DDL here, a
// version bump, the table list and a restore step in pkg/backup.
// TestEveryTableIsClassified there fails until the table is placed.
const LibraryBackupSchemaDDL = `
PRAGMA user_version = 1;

CREATE TABLE users (
    id       INTEGER PRIMARY KEY,
    username TEXT NOT NULL
);

CREATE TABLE photo_albums (
    id         INTEGER PRIMARY KEY,
    name       TEXT NOT NULL,
    parent_id  INTEGER,
    created_at DATETIME NOT NULL,
    updated_at DATETIME NOT NULL,
    smart_type TEXT,
    user_id    INTEGER
);

CREATE TABLE photo_album_items (
    id            INTEGER PRIMARY KEY,
    album_id      INTEGER NOT NULL,
    device_serial TEXT NOT NULL,
    rel_path      TEXT NOT NULL,
    added_at      DATETIME NOT NULL
);

CREATE TABLE photo_favorites (
    id            INTEGER PRIMARY KEY,
    user_id       INTEGER NOT NULL,
    device_serial TEXT NOT NULL,
    rel_path      TEXT NOT NULL,
    created_at    DATETIME NOT NULL
);

CREATE TABLE user_settings (
    user_id  INTEGER PRIMARY KEY,
    settings TEXT NOT NULL
);
`
