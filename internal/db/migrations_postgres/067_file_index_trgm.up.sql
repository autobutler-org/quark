-- Trigram filename search on PostgreSQL (#4606). SQLite's is the FTS5
-- trigram table file_index_fts from 046_file_index; this is its counterpart,
-- a GIN index over the lowered search_name using pg_trgm so
-- db.SearchIndexedFiles answers substring queries without a sequential scan.
--
-- pg_trgm is installed into public under a transaction advisory lock so
-- parallel test schemas share one extension and dropping a test schema
-- never drops it.
DO $$
DECLARE
    trgm_schema TEXT;
BEGIN
    PERFORM pg_advisory_xact_lock(hashtext('quark_ext_pg_trgm'));
    CREATE EXTENSION IF NOT EXISTS pg_trgm SCHEMA public;
    SELECT n.nspname INTO trgm_schema
    FROM pg_extension e
    JOIN pg_namespace n ON n.oid = e.extnamespace
    WHERE e.extname = 'pg_trgm';
    EXECUTE format(
        'CREATE INDEX idx_file_index_search_name_trgm ON file_index USING GIN (search_name %I.gin_trgm_ops)',
        trgm_schema
    );
END
$$;
