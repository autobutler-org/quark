-- Shared per-request state across Quark instances (#2967): resumable upload
-- sessions and their group reservations (S1, S2), single-download tokens (S3),
-- login lockout counters and known addresses (S8), and pending display sign-in
-- and phone connect codes (S16, S17).
--
-- Bearer secrets (download tokens, display QR codes and poll tokens, connect
-- codes) and PII (usernames and IP addresses in the login guard) are stored
-- only as SHA-256 hex digests, never in plaintext.

CREATE SEQUENCE upload_sessions_finished_seq;

CREATE TABLE upload_sessions (
    id               TEXT PRIMARY KEY,
    user_id          BIGINT NOT NULL,
    serial           TEXT NOT NULL DEFAULT '',
    root_dir         TEXT NOT NULL DEFAULT '',
    file_name        TEXT NOT NULL,
    staged_name      TEXT NOT NULL DEFAULT '',
    total_size       BIGINT NOT NULL,
    committed_offset BIGINT NOT NULL DEFAULT 0,
    overwrite        BOOLEAN NOT NULL DEFAULT FALSE,
    keep_both        BOOLEAN NOT NULL DEFAULT FALSE,
    min_number       BIGINT NOT NULL DEFAULT 0,
    sha256           TEXT NOT NULL DEFAULT '',
    state            TEXT NOT NULL DEFAULT 'uploading',
    error_text       TEXT NOT NULL DEFAULT '',
    created_at       TIMESTAMPTZ NOT NULL,
    updated_at       TIMESTAMPTZ NOT NULL,
    expires_at       TIMESTAMPTZ NOT NULL,
    last_progress_at TIMESTAMPTZ NOT NULL,
    finished_seq     BIGINT NOT NULL DEFAULT 0
);

CREATE INDEX idx_upload_sessions_user_state
    ON upload_sessions (user_id, state, created_at);

CREATE INDEX idx_upload_sessions_active_expires
    ON upload_sessions (expires_at)
    WHERE state IN ('uploading', 'committing');

CREATE INDEX idx_upload_sessions_finished_updated
    ON upload_sessions (user_id, updated_at DESC, finished_seq DESC)
    WHERE state NOT IN ('uploading', 'committing');

CREATE TABLE upload_group_reservations (
    user_id         BIGINT NOT NULL,
    serial          TEXT NOT NULL DEFAULT '',
    root_dir        TEXT NOT NULL DEFAULT '',
    group_id        TEXT NOT NULL,
    reserved_number BIGINT NOT NULL,
    members_json    TEXT NOT NULL DEFAULT '[]',
    expires_at      TIMESTAMPTZ NOT NULL,
    PRIMARY KEY (user_id, serial, root_dir, group_id)
);

CREATE INDEX idx_upload_group_reservations_dir
    ON upload_group_reservations (serial, root_dir, expires_at);

CREATE TABLE download_tokens (
    token_hash       TEXT PRIMARY KEY,
    user_id          BIGINT NOT NULL,
    username         TEXT NOT NULL,
    file_path        TEXT NOT NULL,
    serial           TEXT NOT NULL DEFAULT '',
    private_unlocked BOOLEAN NOT NULL DEFAULT FALSE,
    created_at       TIMESTAMPTZ NOT NULL,
    last_seen        TIMESTAMPTZ NOT NULL,
    started          BOOLEAN NOT NULL DEFAULT FALSE,
    in_flight        BIGINT NOT NULL DEFAULT 0,
    expires_at       TIMESTAMPTZ NOT NULL
);

CREATE INDEX idx_download_tokens_expires
    ON download_tokens (expires_at);

CREATE TABLE login_guard_records (
    key_hash     TEXT PRIMARY KEY,
    failures     BIGINT NOT NULL DEFAULT 0,
    last_failure TIMESTAMPTZ NOT NULL,
    locked_until TIMESTAMPTZ NOT NULL
);

CREATE INDEX idx_login_guard_records_last_failure
    ON login_guard_records (last_failure);

CREATE TABLE login_guard_known (
    pair_hash  TEXT PRIMARY KEY,
    last_seen  TIMESTAMPTZ NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL
);

CREATE INDEX idx_login_guard_known_expires_at
    ON login_guard_known (expires_at);

CREATE TABLE auth_pending_codes (
    poll_hash   TEXT PRIMARY KEY,
    kind        TEXT NOT NULL,
    code_hash   TEXT NOT NULL UNIQUE,
    approved_by BIGINT NOT NULL DEFAULT 0,
    unlock      BOOLEAN NOT NULL DEFAULT FALSE,
    session_id  TEXT NOT NULL DEFAULT '',
    expires_at  TIMESTAMPTZ NOT NULL
);

CREATE INDEX idx_auth_pending_codes_kind_expires
    ON auth_pending_codes (kind, expires_at);
