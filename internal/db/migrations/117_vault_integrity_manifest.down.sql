-- cspell:ignore pkey
DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM vault_items
        GROUP BY id
        HAVING COUNT(*) > 1
    ) THEN
        RAISE EXCEPTION 'cannot revert vault_items primary key: multiple accounts share an item id';
    END IF;
END $$;

ALTER TABLE vault_items
    DROP CONSTRAINT vault_items_pkey,
    ADD CONSTRAINT vault_items_pkey PRIMARY KEY (id);

ALTER TABLE vault_keys
    DROP CONSTRAINT IF EXISTS vault_keys_manifest_counter_non_negative,
    DROP CONSTRAINT IF EXISTS vault_keys_manifest_consistency,
    DROP COLUMN IF EXISTS manifest_counter,
    DROP COLUMN IF EXISTS manifest;
