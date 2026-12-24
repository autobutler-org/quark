-- Optional AES-256-GCM sealed secret for scopes whose wire protocol needs
-- server-side secret recovery (OpenSubsonic token+salt md5(password + s), #3003).
-- NULL for scopes verified with salted SHA-256 alone (such as books:opds).
ALTER TABLE device_passwords
    ADD COLUMN sealed_secret BYTEA;

CREATE INDEX idx_device_passwords_scope_prefix
    ON device_passwords (scope, prefix);
