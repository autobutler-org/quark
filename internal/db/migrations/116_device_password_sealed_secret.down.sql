DROP INDEX IF EXISTS idx_device_passwords_scope_prefix;

ALTER TABLE device_passwords
    DROP COLUMN IF EXISTS sealed_secret;
