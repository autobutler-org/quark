-- Drop the unused vfs_db_entries table left behind after DBVFS was removed (#4596).
DROP INDEX IF EXISTS idx_vfs_db_entries_ns_path;
DROP TABLE IF EXISTS vfs_db_entries;
