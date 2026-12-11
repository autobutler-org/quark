package db

// LibraryBackupVersion is the format of the library backup file, stored in
// its user_version. It moves when LibraryBackupSchemaDDL does, and a restore
// refuses a version it does not know rather than guess at its columns.
// Version 3 added photo_visibility, each account's archive and private marks
// (#3499). Version 4 added photo_albums.rules and photo_album_exclusions,
// rule-based collections (#3570). Version 5 added photo_tags and
// photo_tag_items, the tags each account typed onto its photos (#3567).
// Version 6 added photo_albums.auto_add and auto_add_paused and
// photo_album_items.auto_added, albums that fill themselves (#3568).
// Version 7 added photo_albums.cover_item_id and
// photo_album_items.sort_position, an album's cover and custom order (#4194).
// Version 8 added photo_captions, the captions typed onto photos (#4176).
const LibraryBackupVersion = 8

// LibraryBackupSchemaDDL is the schema of the library backup file pkg/backup
// writes beside a snapshot (#4214), library_backup.db: each account's albums
// and collections, favorites, archive and private marks, tags, the captions
// typed onto photos, settings, and
// which of its devices have copied photos. Like
// ChatBackupSchemaDDL it is a transport format:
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
PRAGMA user_version = 8;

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
    user_id    INTEGER,
    rules      TEXT,
    auto_add        TEXT,
    auto_add_paused BOOLEAN NOT NULL,
    cover_item_id   INTEGER
);

CREATE TABLE photo_album_items (
    id            INTEGER PRIMARY KEY,
    album_id      INTEGER NOT NULL,
    device_serial TEXT NOT NULL,
    rel_path      TEXT NOT NULL,
    added_at      DATETIME NOT NULL,
    auto_added    BOOLEAN NOT NULL,
    sort_position INTEGER
);

CREATE TABLE photo_album_exclusions (
    id            INTEGER PRIMARY KEY,
    album_id      INTEGER NOT NULL,
    device_serial TEXT NOT NULL,
    rel_path      TEXT NOT NULL,
    created_at    DATETIME NOT NULL
);

CREATE TABLE photo_favorites (
    id            INTEGER PRIMARY KEY,
    user_id       INTEGER NOT NULL,
    device_serial TEXT NOT NULL,
    rel_path      TEXT NOT NULL,
    created_at    DATETIME NOT NULL
);

CREATE TABLE photo_visibility (
    id            INTEGER PRIMARY KEY,
    user_id       INTEGER NOT NULL,
    device_serial TEXT NOT NULL,
    rel_path      TEXT NOT NULL,
    state         TEXT NOT NULL,
    created_at    DATETIME NOT NULL
);

CREATE TABLE photo_tags (
    id         INTEGER PRIMARY KEY,
    user_id    INTEGER NOT NULL,
    name       TEXT NOT NULL,
    name_key   TEXT NOT NULL,
    created_at DATETIME NOT NULL
);

CREATE TABLE photo_tag_items (
    id            INTEGER PRIMARY KEY,
    tag_id        INTEGER NOT NULL,
    device_serial TEXT NOT NULL,
    rel_path      TEXT NOT NULL,
    added_at      DATETIME NOT NULL
);

CREATE TABLE photo_captions (
    id            INTEGER PRIMARY KEY,
    device_serial TEXT NOT NULL,
    rel_path      TEXT NOT NULL,
    caption       TEXT NOT NULL,
    updated_at    DATETIME NOT NULL
);

CREATE TABLE user_settings (
    user_id  INTEGER PRIMARY KEY,
    settings TEXT NOT NULL
);

CREATE TABLE photo_backup_devices (
    id                 INTEGER PRIMARY KEY,
    user_id            INTEGER NOT NULL,
    client_id          TEXT NOT NULL,
    platform           TEXT NOT NULL,
    library_count      INTEGER,
    library_newest_at  DATETIME,
    library_checked_at DATETIME,
    last_upload_at     DATETIME,
    created_at         DATETIME NOT NULL
);

CREATE TABLE photo_backup_uploads (
    id               INTEGER PRIMARY KEY,
    backup_device_id INTEGER NOT NULL,
    device_serial    TEXT NOT NULL,
    rel_path         TEXT NOT NULL
);
`
