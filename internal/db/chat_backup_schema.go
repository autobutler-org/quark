package db

// ChatBackupVersion is the format of the chat backup file, stored in its
// user_version. It moves when ChatBackupSchemaDDL does, and a restore refuses
// a version it does not know rather than guess at its columns.
const ChatBackupVersion = 8

// ChatBackupSchemaDDL is the schema of the chat backup file pkg/backup writes
// beside a snapshot (#2428). It is a transport format, not a database anyone
// queries: each chat table has the live table's columns in the live table's
// order, and none of its foreign keys, indexes or triggers. The live schema
// enforces all of that again when a restore loads the rows.
//
// users and groups are a directory, not the accounts: the name behind every id
// the chat rows mention, so a restore can find the same account on a Quark
// that numbered its accounts differently. No password hash is ever copied.
//
// A migration that changes a chat table changes this too, and bumps
// ChatBackupVersion when a restore could no longer read the file;
// TestChatBackupSchema_MatchesLiveTables in pkg/backup fails until the columns
// agree. chat_messages.client_message_id (#3531) is exported but never
// restored, so it left the version at 1: a file with or without it restores
// the same. Version 2 added chat_polls and chat_poll_answers (#3893).
// Version 3 added chat_attachments (#2425). chat_channels.dm_key (#2423) is
// exported but never restored, as client_message_id is: it names accounts by
// their ids, which a restore renumbers, so the restore works it out again
// from the members it restored. chat_channels.forked is exported and not
// restored either, so a file without it still reads: a restored
// conversation loses the line saying it was started from an earlier one.
// Version 4 gave chat_poll_answers its voter_tag: an anonymous poll's answer
// carries the tag and no user_id (#3942). Version 5 added
// chat_channels.anonymous and chat_channel_pseudonyms (#2949): an anonymous
// channel's reactions, answers, grants and events bind its pseudonyms, so they
// travel with it, and a restore that dropped the flag would show every member
// by account. A pseudonym carries the public keys its account published for
// the channel, which its grants and events there are checked against.
// Version 6 gave chat_messages its root_id: a side conversation's reply
// restores as a reply (#4345), so a file without the column cannot restore
// its branches. Version 7 added chat_channels.slow_mode_seconds (#4434), which
// a restore brings back, so a channel keeps the slow mode its managers set.
// Version 8 added chat_channels.hide_history and chat_channel_joins (#4426):
// a channel that hides its history from new members restores still hiding it,
// with each member's first key version, so a restore neither shows a newcomer
// the history nor hides it from someone who could already read it.
const ChatBackupSchemaDDL = `
PRAGMA user_version = 8;

CREATE TABLE users (
    id       INTEGER PRIMARY KEY,
    username TEXT NOT NULL
);

CREATE TABLE groups (
    id   INTEGER PRIMARY KEY,
    name TEXT NOT NULL
);

CREATE TABLE chat_servers (
    id         INTEGER PRIMARY KEY,
    name       TEXT NOT NULL,
    created_at DATETIME NOT NULL
);

CREATE TABLE chat_channels (
    id         INTEGER PRIMARY KEY,
    server_id  INTEGER NOT NULL,
    kind       TEXT NOT NULL,
    name       TEXT NOT NULL,
    topic      TEXT NOT NULL,
    is_default INTEGER NOT NULL,
    created_by INTEGER,
    created_at DATETIME NOT NULL,
    dm_key     TEXT,
    forked     INTEGER NOT NULL,
    anonymous  INTEGER NOT NULL,
    slow_mode_seconds INTEGER NOT NULL,
    hide_history INTEGER NOT NULL
);

CREATE TABLE chat_channel_joins (
    channel_id    INTEGER NOT NULL,
    user_id       INTEGER NOT NULL,
    first_version INTEGER NOT NULL,
    PRIMARY KEY (channel_id, user_id)
);

CREATE TABLE chat_channel_pseudonyms (
    channel_id   INTEGER NOT NULL,
    user_id      INTEGER NOT NULL,
    pseudonym_id INTEGER NOT NULL,
    alias        TEXT NOT NULL,
    box_public_key  BLOB,
    sign_public_key BLOB,
    PRIMARY KEY (channel_id, user_id)
);

CREATE TABLE chat_channel_members (
    id          INTEGER PRIMARY KEY,
    channel_id  INTEGER NOT NULL,
    user_id     INTEGER,
    group_id    INTEGER,
    permissions INTEGER NOT NULL
);

CREATE TABLE user_chat_keys (
    user_id             INTEGER PRIMARY KEY,
    box_public_key      BLOB NOT NULL,
    sign_public_key     BLOB NOT NULL,
    wrapped_by_password BLOB NOT NULL,
    salt_pw             BLOB NOT NULL,
    wrapped_by_phrase   BLOB,
    salt_rp             BLOB,
    kdf_params          TEXT NOT NULL,
    created_at          DATETIME NOT NULL,
    updated_at          DATETIME NOT NULL
);

CREATE TABLE chat_channel_keys (
    channel_id INTEGER NOT NULL,
    version    INTEGER NOT NULL,
    created_by INTEGER,
    created_at DATETIME NOT NULL,
    PRIMARY KEY (channel_id, version)
);

CREATE TABLE chat_key_grants (
    id               INTEGER PRIMARY KEY,
    channel_id       INTEGER NOT NULL,
    version          INTEGER NOT NULL,
    user_id          INTEGER,
    sealed_key       BLOB NOT NULL,
    granted_by       INTEGER,
    granter_sign_key BLOB NOT NULL,
    signature        BLOB NOT NULL,
    created_at       DATETIME NOT NULL
);

CREATE TABLE chat_channel_events (
    id              INTEGER PRIMARY KEY,
    channel_id      INTEGER NOT NULL,
    kind            TEXT NOT NULL,
    actor_id        INTEGER,
    payload         TEXT NOT NULL,
    signature       BLOB,
    signer_sign_key BLOB,
    created_at      DATETIME NOT NULL
);

CREATE TABLE chat_messages (
    id                INTEGER PRIMARY KEY,
    channel_id        INTEGER NOT NULL,
    author_id         INTEGER,
    key_version       INTEGER NOT NULL,
    ciphertext        BLOB,
    created_at        DATETIME NOT NULL,
    edited_at         DATETIME,
    deleted_at        DATETIME,
    nonce             BLOB,
    client_message_id TEXT,
    root_id           INTEGER
);

CREATE TABLE chat_reactions (
    id          INTEGER PRIMARY KEY,
    message_id  INTEGER NOT NULL,
    user_id     INTEGER NOT NULL,
    key_version INTEGER NOT NULL,
    ciphertext  BLOB NOT NULL,
    created_at  DATETIME NOT NULL
);

CREATE TABLE chat_polls (
    message_id          INTEGER PRIMARY KEY,
    closes_at           DATETIME,
    closed_at           DATETIME,
    allow_change        BOOLEAN NOT NULL,
    anonymous           BOOLEAN NOT NULL,
    results_after_close BOOLEAN NOT NULL
);

CREATE TABLE chat_poll_answers (
    id          INTEGER PRIMARY KEY,
    message_id  INTEGER NOT NULL,
    user_id     INTEGER,
    key_version INTEGER NOT NULL,
    ciphertext  BLOB NOT NULL,
    created_at  DATETIME NOT NULL,
    updated_at  DATETIME NOT NULL,
    voter_tag   BLOB
);

CREATE TABLE chat_attachments (
    id          TEXT PRIMARY KEY,
    channel_id  INTEGER NOT NULL,
    message_id  INTEGER,
    uploader_id INTEGER NOT NULL,
    byte_size   INTEGER NOT NULL,
    created_at  DATETIME NOT NULL
);
`
